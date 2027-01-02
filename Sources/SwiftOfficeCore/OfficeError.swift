import Foundation

/// A place in a document. The indices count from 0; `description` prints them from 1, as Office does.
///
/// New cases can appear in minor versions, so write a `default` branch.
public enum DocumentLocation: Sendable, Hashable, CustomStringConvertible {
    /// Zero-based index in `Presentation.slides`.
    case slide(Int)
    /// Zero-based index of a Word section.
    case section(Int)
    /// Zero-based index in `Workbook.sheets`, the tab name, and a cell reference such as `B2` when one cell is meant.
    case sheet(Int, name: String? = nil, cell: String? = nil)
    /// Path of a part inside the file, such as `/word/document.xml`.
    case part(String)

    public var description: String {
        switch self {
        case .slide(let index):
            return "slide \(index + 1)"
        case .section(let index):
            return "section \(index + 1)"
        case .sheet(let index, let name, let cell):
            var label = "sheet \(index + 1)"
            if let name, !name.isEmpty {
                label += " \"\(name)\""
            }
            if let cell, !cell.isEmpty {
                label += " (\(cell))"
            }
            return label
        case .part(let partPath):
            return partPath
        }
    }
}

/// In JSON: `{"slide": 0}`, `{"section": 0}`, `{"sheet": 0, "name": "Data", "cell": "B2"}` or `{"part": "/word/document.xml"}`.
extension DocumentLocation: Codable {
    private enum CodingKeys: String, CodingKey { case slide, section, sheet, name, cell, part }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let index = try container.decodeIfPresent(Int.self, forKey: .slide) {
            self = .slide(index)
        } else if let index = try container.decodeIfPresent(Int.self, forKey: .section) {
            self = .section(index)
        } else if let index = try container.decodeIfPresent(Int.self, forKey: .sheet) {
            self = .sheet(
                index, name: try container.decodeIfPresent(String.self, forKey: .name),
                cell: try container.decodeIfPresent(String.self, forKey: .cell)
            )
        } else {
            self = .part(try container.decode(String.self, forKey: .part))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .slide(let index): try container.encode(index, forKey: .slide)
        case .section(let index): try container.encode(index, forKey: .section)
        case .sheet(let index, let name, let cell):
            try container.encode(index, forKey: .sheet)
            try container.encodeIfPresent(name, forKey: .name)
            try container.encodeIfPresent(cell, forKey: .cell)
        case .part(let path): try container.encode(path, forKey: .part)
        }
    }
}

/// One finding of `validate()`.
public struct ValidationIssue: Sendable, Hashable, Codable, CustomStringConvertible {
    /// How much a finding matters. The order is `info` < `warning` < `error`.
    public enum Severity: String, Sendable, Hashable, Codable, Comparable, CaseIterable {
        /// For your information.
        case info
        /// The file can be saved, but something is missing, unsafe or shown differently by other applications.
        case warning
        /// The content breaks a rule of the format. An application can repair or refuse the file.
        case error

        private var rank: Int {
            switch self {
            case .info: return 0
            case .warning: return 1
            case .error: return 2
            }
        }

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    public var severity: Severity
    /// Stable identifier to test for, such as `XLSX_INVALID_COLOR`. The prefix names the format.
    public var code: String
    /// `nil` when the finding is about the whole document.
    public var location: DocumentLocation?
    /// Name of the shape, sheet, table or cell, when there is one.
    public var elementName: String?
    /// English text for people. It can change between versions; compare `code` instead.
    public var message: String

    /// Zero-based slide index, or `nil` when `location` is not a slide.
    package var slideIndex: Int? {
        get {
            if case .slide(let index) = location {
                return index
            }
            return nil
        }
        set {
            if let newValue {
                location = .slide(newValue)
            } else if case .slide = location {
                location = nil
            }
        }
    }

    package init(
        severity: Severity,
        code: String,
        slideIndex: Int? = nil,
        elementName: String? = nil,
        message: String
    ) {
        self.severity = severity
        self.code = code
        self.location = slideIndex.map { .slide($0) }
        self.elementName = elementName
        self.message = message
    }

    package init(
        severity: Severity,
        code: String,
        location: DocumentLocation?,
        elementName: String? = nil,
        message: String
    ) {
        self.severity = severity
        self.code = code
        self.location = location
        self.elementName = elementName
        self.message = message
    }

    public var description: String {
        var locText = ""
        if let location {
            locText += location.description
        }
        if let elementName, !elementName.isEmpty {
            locText += locText.isEmpty ? "\"\(elementName)\"" : ", \"\(elementName)\""
        }
        let prefix = locText.isEmpty ? "" : " (\(locText))"
        return "[\(severity.rawValue.uppercased())] \(code)\(prefix): \(message)"
    }
}

/// The findings of `validate()`.
///
/// A report without errors does not guarantee that saving works. Saving also checks values that `validate()` does not
/// look at, such as a number that is not finite or a column that is too wide, and throws for them.
public struct ValidationReport: Sendable, Hashable, Codable, CustomStringConvertible {
    public var issues: [ValidationIssue]

    package init(issues: [ValidationIssue] = []) {
        self.issues = issues
    }

    /// True when at least one issue has the severity `error`. Warnings do not count.
    public var hasErrors: Bool {
        issues.contains { $0.severity == .error }
    }

    public var errors: [ValidationIssue] {
        issues.filter { $0.severity == .error }
    }

    public var warnings: [ValidationIssue] {
        issues.filter { $0.severity == .warning }
    }

    public var description: String {
        if issues.isEmpty { return "No validation issues." }
        return issues.map(\.description).joined(separator: "\n")
    }
}

/// What goes wrong in SwiftOffice. Every function that throws throws this type.
///
/// Test for the case in code and show `description` to people. The text is English and can change between versions. New
/// cases can appear in minor versions, so write a `default` branch.
public enum OfficeError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    /// The data is not an Office document, or one of another kind than asked for, for example a workbook opened as
    /// `WordDocument`.
    case wrongFileType(String)
    /// The document is damaged. `part` names the part of the file, when it is known.
    case damaged(String, part: String? = nil)
    /// The file needs a password and none was given.
    case passwordRequired
    /// The password does not open the file.
    case wrongPassword
    /// The file is encrypted in a way that SwiftOffice cannot open.
    case unsupportedEncryption(String)
    /// The file is of a macro type or contains macros, and `allowMacros` is `false`.
    case macrosNotAllowed(String)
    /// The document is larger, deeper or more complex than `SecurityLimits` allows.
    case limitExceeded(String)
    /// The document cannot be written in the requested format, for example a workbook as `.docx`.
    case unsupportedConversion(String)
    /// A picture has a format that cannot be read, or that cannot be converted on this platform.
    case unsupportedPicture(String)
    /// The document contains something that Office would not accept, so it was not saved. The report says what.
    case invalidContent(ValidationReport)
    /// A parameter has an impossible value, such as a page that does not exist or an empty password.
    case invalidArgument(String)
    /// A file could not be read or written. `code` tells apart a missing file, a missing permission and a full disk,
    /// when the system says so.
    case fileAccess(String, code: CocoaError.Code? = nil)
    /// The operating system could not do its part, for example create a picture.
    case systemFailure(String)

    public var description: String {
        switch self {
        case .wrongFileType(let detail), .invalidArgument(let detail), .fileAccess(let detail, _), .systemFailure(let detail),
             .unsupportedConversion(let detail):
            detail
        case .damaged(let detail, let part):
            "The document is damaged" + (part.map { " in \($0)" } ?? "") + ": " + detail
        case .passwordRequired:
            "The document needs a password."
        case .wrongPassword:
            "The password is wrong."
        case .unsupportedEncryption(let detail):
            "The encryption is not supported: \(detail)"
        case .macrosNotAllowed(let detail):
            "Macros are not allowed: \(detail)"
        case .limitExceeded(let detail):
            "A safety limit was exceeded: \(detail)"
        case .unsupportedPicture(let detail):
            "The picture is not supported: \(detail)"
        case .invalidContent(let report):
            "The document has invalid content:\n\(report.description)"
        }
    }

    public var errorDescription: String? { description }
}

// MARK: - Errors with a Fixed Text

extension OfficeError {
    package static func missingPart(_ path: String) -> Self { .damaged("A required part is missing.", part: path) }

    package static let binaryOffice = Self.wrongFileType(
        "The file is in the binary format of Office 97 to 2003 (.doc, .xls or .ppt). Open it with OfficeDocument."
    )

    package static func fileAccess(_ message: String, _ error: any Error) -> Self {
        .fileAccess("\(message): \(error.localizedDescription)", code: (error as? CocoaError)?.code)
    }

    /// Runs `work` and turns the errors of the system into `fileAccess`.
    package static func accessingFile<Result>(_ message: String, _ work: () throws -> Result) throws(OfficeError) -> Result {
        do {
            return try work()
        } catch let error as OfficeError {
            throw error
        } catch {
            throw .fileAccess(message, error)
        }
    }

    package static func fileAccess(_ message: String, errno code: Int32) -> Self {
        let known: CocoaError.Code? = switch code {
        case 1, 13: .fileReadNoPermission
        case 2: .fileReadNoSuchFile
        case 28: .fileWriteOutOfSpace
        default: nil
        }
        return .fileAccess(message, code: known)
    }

    /// Content that saving refuses.
    package static func invalidContent(_ message: String, code: String) -> Self {
        .invalidContent(ValidationReport(issues: [ValidationIssue(severity: .error, code: code, location: nil, message: message)]))
    }

    package static func invalidCell(_ detail: String) -> Self {
        .invalidContent("Invalid cell: \(detail)", code: "XLSX_INVALID_CELL")
    }
    package static func invalidWorkbook(_ detail: String) -> Self { .invalidContent(detail, code: "XLSX_INVALID_WORKBOOK") }
    package static func invalidSheetName(_ name: String) -> Self {
        .invalidContent("The sheet name '\(name)' is not allowed or is used twice.", code: "XLSX_INVALID_SHEET_NAME")
    }
    package static func invalidAddress(_ text: String) -> Self { .invalidArgument("'\(text)' is not a cell or range of a worksheet.") }
    package static func sheetOutOfRange(_ index: Int) -> Self { .invalidArgument("There is no worksheet with index \(index).") }
    package static func unknownSheet(_ name: String) -> Self { .invalidArgument("There is no worksheet named '\(name)'.") }
    package static let invalidCSV = Self.damaged("A quoted field of the delimited text is not closed or is followed by text.")
    package static let invalidSeparator = Self.invalidArgument("The separator must be one character, and not a quote or a line break.")
    package static let outputTooLarge = Self.limitExceeded("The worksheets have too many cells or pages to lay out.")

    package static func pageOutOfRange(_ index: Int) -> Self { .invalidArgument("There is no page with index \(index).") }
    package static let emptyDocument = Self.unsupportedConversion("The document has no pages.")
    package static let singlePageRequired = Self.invalidArgument(
        "SVG, PNG and JPEG hold one page. Choose one with page(at:), or write all with exportPages(_:to:)."
    )
    package static let invalidPageSize = Self.invalidContent("The page width and height must be positive.", code: "INVALID_PAGE_SIZE")
    package static let invalidImageSize = Self.invalidArgument(
        "The picture would have no pixels, more than 16,384 on one side, or more than 32 million."
    )
    package static let invalidQuality = Self.invalidArgument("The JPEG quality must be from 0 to 1.")
    package static let sceneTooComplex = Self.limitExceeded(
        "A page has too many objects, a table or chart is too large, or groups are nested too deeply."
    )
    package static let encodingFailed = Self.systemFailure("The operating system could not create the picture.")
    package static let localDirectoryRequired = Self.invalidArgument("The destination must be a local folder.")
}

/// Parser and serializer limits that guard against malformed or hostile input. Exceeding a limit throws `OfficeError.limitExceeded`.
///
/// Default limits are tuned for untrusted input. Raise a limit only for trusted files.
public struct SecurityLimits: Sendable, Hashable, Codable {
    /// Size of the file itself in bytes, when opening and when saving. Default: 512 MB.
    public var maxArchiveSize: Int
    /// Unpacked size of one part, picture or media file in bytes. Default: 256 MB.
    public var maxEntryUncompressedSize: Int
    /// Unpacked size of all parts together in bytes. Default: 1 GB.
    public var maxTotalUncompressedSize: Int
    /// Number of parts in the file. Default: 32,768.
    public var maxEntryCount: Int
    /// How many times larger than its packed size content may become. Small parts are exempt. 0 turns the check off.
    public var maxCompressionRatio: Int
    /// Nesting of XML elements, and of shape groups on a slide.
    public var maxXMLDepth: Int
    /// Elements held in memory for one XML part. Streamed rows and shared strings count one at a time.
    public var maxXMLNodeCount: Int
    /// Longest side of a picture in pixels.
    public var maxImageDimension: Int
    /// Width times height of a picture in pixels.
    public var maxImagePixels: Int
    public var maxSlideCount: Int
    /// Shapes on one slide, including those inside groups, and drawings on one worksheet.
    public var maxElementsPerSlide: Int
    /// Total PBKDF2 rounds across encrypted OpenDocument parts.
    public var maxEncryptionIterations: Int {
        get { encryptionIterations ?? 10_000_000 }
        set { encryptionIterations = newValue == 10_000_000 ? nil : newValue }
    }
    private var encryptionIterations: Int?

    public init(
        maxArchiveSize: Int = 512 * 1024 * 1024,
        maxEntryUncompressedSize: Int = 256 * 1024 * 1024,
        maxTotalUncompressedSize: Int = 1024 * 1024 * 1024,
        maxEntryCount: Int = 32_768,
        maxCompressionRatio: Int = 200,
        maxXMLDepth: Int = 64,
        maxXMLNodeCount: Int = 2_000_000,
        maxImageDimension: Int = 30_000,
        maxImagePixels: Int = 250_000_000,
        maxSlideCount: Int = 5_000,
        maxElementsPerSlide: Int = 5_000,
        maxEncryptionIterations: Int = 10_000_000
    ) {
        self.maxArchiveSize = maxArchiveSize
        self.maxEntryUncompressedSize = maxEntryUncompressedSize
        self.maxTotalUncompressedSize = maxTotalUncompressedSize
        self.maxEntryCount = maxEntryCount
        self.maxCompressionRatio = maxCompressionRatio
        self.maxXMLDepth = maxXMLDepth
        self.maxXMLNodeCount = maxXMLNodeCount
        self.maxImageDimension = maxImageDimension
        self.maxImagePixels = maxImagePixels
        self.maxSlideCount = maxSlideCount
        self.maxElementsPerSlide = maxElementsPerSlide
        self.maxEncryptionIterations = maxEncryptionIterations
    }

    /// The default values of the initializer.
    public static let standard = SecurityLimits()
    package static let `default` = standard
}
