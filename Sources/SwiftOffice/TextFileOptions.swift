import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

/// The format names that the C library, its bindings and the command line accept.
package enum FormatName {
    /// What can be written as a PDF, with names for the kinds that need no other choice.
    package static let pdfKinds: KeyValuePairs<String, PDFExportOptions> = [
        "pdf": PDFExportOptions(),
        "pdfa-2b": PDFExportOptions(conformance: .pdfA2b),
        "pdfa-2u": PDFExportOptions(conformance: .pdfA2u),
        "pdfa-2a": PDFExportOptions(conformance: .pdfA2a),
        "pdf-tagged": PDFExportOptions(isTagged: true)
    ]
    package static let all = OfficeSaveFormat.allCases.map(\.rawValue) + pdfKinds.map(\.key) + ["html", "svg", "png", "jpeg", "md", "txt"]

    /// The kind of PDF that a canonical name stands for; `nil` for other formats.
    package static func pdfOptions(_ name: String) -> PDFExportOptions? { pdfKinds.first { $0.key == name }?.value }

    /// One spelling for names such as `.JPG`. Throws `OfficeError.invalidArgument` for an unknown name. A known format that
    /// does not suit the document is another error: `.unsupportedConversion`.
    package static func canonical(_ name: String) throws -> String {
        let plain = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let format = ["jpg": "jpeg", "htm": "html", "markdown": "md", "text": "txt"][plain] ?? plain
        guard all.contains(format) else { throw OfficeError.invalidArgument("Unknown format '\(name)'.") }
        return format
    }
}

/// What a caller chose for reading or writing CSV and TSV. `nil` keeps the default of the format.
package struct TextFileOptions: Decodable, Hashable, Sendable {
    /// The worksheet to write, by index from zero or by name. Reading has no use for these two.
    package var sheetIndex: Int?
    package var sheetName: String?
    package var separator: String?
    package var infersTypes: Bool?
    /// `all`, `formulasOnly` or `none`.
    package var formulaEscaping: String?
    package var unescapesProtectedFormulas: Bool?
    package var readsSeparatorLine: Bool?

    private enum CodingKeys: String, CodingKey {
        case sheetIndex, sheetName, separator, infersTypes, formulaEscaping, unescapesProtectedFormulas, readsSeparatorLine
    }

    package init() {}

    /// Refuses unknown keys and `null`, so that a mistake does not silently keep a default.
    package init(json: String) throws {
        struct AnyValue: Decodable {
            let isNull: Bool
            init(from decoder: any Decoder) throws { isNull = try decoder.singleValueContainer().decodeNil() }
        }
        let data = Data(json.utf8)
        do {
            self = try JSONDecoder().decode(Self.self, from: data)
            let values = try JSONDecoder().decode([String: AnyValue].self, from: data)
            for (key, value) in values.sorted(by: { $0.key < $1.key }) {
                guard CodingKeys(rawValue: key) != nil else { throw OfficeError.invalidArgument("Unknown CSV option '\(key)'.") }
                guard !value.isNull else { throw OfficeError.invalidArgument("The CSV option '\(key)' is null. Leave it out.") }
            }
        } catch let error as DecodingError {
            throw OfficeError.invalidArgument("The CSV options are not a JSON object with the expected types: \(error)")
        }
    }

    package func delimitedText(for format: String) throws -> DelimitedTextOptions {
        var options: DelimitedTextOptions = format == "tsv" ? .tsv : .csv
        if let separator {
            let scalars = Array(separator.unicodeScalars)
            guard scalars.count == 1, !["\"", "\r", "\n"].contains(scalars[0]) else { throw OfficeError.invalidSeparator }
            options.separator = Character(scalars[0])
        }
        switch formulaEscaping {
        case nil: break
        case "all": options.formulaEscaping = .all
        case "formulasOnly": options.formulaEscaping = .formulasOnly
        case "none": options.formulaEscaping = .none
        case let other?:
            throw OfficeError.invalidArgument("Unknown formula escaping '\(other)'. Use all, formulasOnly or none.")
        }
        if let infersTypes { options.infersTypes = infersTypes }
        if let unescapesProtectedFormulas { options.unescapesProtectedFormulas = unescapesProtectedFormulas }
        if let readsSeparatorLine { options.readsSeparatorLine = readsSeparatorLine }
        return options
    }

    /// The index of the chosen worksheet, or `nil` without a choice.
    func chosenSheet(in book: Workbook) throws -> Int? {
        guard let sheetName else {
            if let sheetIndex, !book.sheets.indices.contains(sheetIndex) { throw OfficeError.sheetOutOfRange(sheetIndex) }
            return sheetIndex
        }
        guard sheetIndex == nil else { throw OfficeError.invalidArgument("Choose a worksheet by index or by name, not both.") }
        let match = book.sheets.firstIndex { $0.name.caseInsensitiveCompare(sheetName) == .orderedSame }
        guard let match else { throw OfficeError.unknownSheet(sheetName) }
        return match
    }
}
