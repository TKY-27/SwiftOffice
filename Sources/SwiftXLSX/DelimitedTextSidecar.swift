import SwiftOfficeCore

/// What plain CSV or TSV leaves out of a sheet: the types of the cells, formulas, number formats and other styles, and the
/// settings and objects of the sheet.
///
/// Save it next to the text, for example as JSON. The text stays ordinary CSV for every other program. The JSON has what that
/// of a ``Worksheet`` has: everything but rich text inside of cells.
///
/// ```swift
/// let (text, sidecar) = try sheet.csvWithSidecar()
/// let json = try JSONEncoder().encode(sidecar)
/// let same = try Worksheet(csv: text, sidecar: JSONDecoder().decode(DelimitedTextSidecar.self, from: json))
/// ```
public struct DelimitedTextSidecar: Sendable, Hashable, Codable {
    private enum CodingKeys: String, CodingKey {
        case version, separator, formulaEscaping, sheet
    }

    private static let currentVersion = 1
    private static let escapingNames: [DelimitedTextOptions.FormulaEscaping: String] = [
        .all: "all", .formulasOnly: "formulasOnly", .none: "none"
    ]

    let separator: Character
    let formulaEscaping: DelimitedTextOptions.FormulaEscaping
    let sheet: Worksheet

    init(options: DelimitedTextOptions, sheet: Worksheet) {
        (separator, formulaEscaping, self.sheet) = (options.separator, options.formulaEscaping, sheet)
    }

    /// Throws `OfficeError.invalidContent` for the sidecar of a later version.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw OfficeError.invalidContent("The CSV sidecar has the unknown version \(version)", code: "CSV_SIDECAR_VERSION")
        }
        let text = try container.decode(String.self, forKey: .separator)
        guard text.count == 1, let character = text.first else { throw OfficeError.invalidCSV }
        separator = character
        let name = try container.decode(String.self, forKey: .formulaEscaping)
        guard let escaping = Self.escapingNames.first(where: { $0.value == name })?.key else { throw OfficeError.invalidCSV }
        formulaEscaping = escaping
        sheet = try container.decode(Worksheet.self, forKey: .sheet)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(String(separator), forKey: .separator)
        try container.encode(Self.escapingNames[formulaEscaping], forKey: .formulaEscaping)
        try container.encode(sheet, forKey: .sheet)
    }
}

extension Worksheet {
    /// The text of `csv(options:)` with everything that it leaves out.
    public func csvWithSidecar(options: DelimitedTextOptions = .csv) throws -> (csv: String, sidecar: DelimitedTextSidecar) {
        (try csv(options: options), DelimitedTextSidecar(options: options, sheet: self))
    }

    /// The sheet of `csvWithSidecar(options:)`.
    ///
    /// The text can have changed since. A field with another content replaces the value and formula of its cell, and its type
    /// is detected as in `init(csv:options:)`. An apostrophe that protects a formula is removed, as the export added them. The
    /// style stays.
    public init(csv: String, sidecar: DelimitedTextSidecar) throws {
        let written = DelimitedTextOptions(separator: sidecar.separator, formulaEscaping: sidecar.formulaEscaping)
        let reading = DelimitedTextOptions(unescapesProtectedFormulas: sidecar.formulaEscaping != .none)
        let fields = try Worksheet(
            csv: csv, options: .init(separator: sidecar.separator, infersTypes: false), keepsEmptyFields: false
        )
        var sheet = sidecar.sheet
        for address in Set(fields.cells.keys).union(sheet.cells.keys) {
            let field: String = if case .text(let text)? = fields.cells[address]?.value { text } else { "" }
            let original = try DelimitedTextCodec.formatCellForCSV(sheet.cells[address]?.value ?? .blank, options: written)
            guard !field.isExactly(original) else { continue }
            let style = sheet.cells[address]?.style ?? CellStyle()
            let value = DelimitedTextCodec.convertField(field, options: reading)
            sheet.cells[address] = value == .blank && style == CellStyle() ? nil : Cell(value, style: style)
        }
        self = sheet
    }
}
