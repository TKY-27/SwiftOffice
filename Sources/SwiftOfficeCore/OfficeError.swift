import Foundation

public enum ValidationLocation: Sendable, Hashable, Codable, CustomStringConvertible {
    case slide(Int)
    case section(Int)
    case sheet(Int, name: String? = nil, cell: String? = nil)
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

public struct ValidationIssue: Sendable, Hashable, Codable, CustomStringConvertible {
    public enum Severity: String, Sendable, Hashable, Codable, Comparable, CaseIterable {
        case info
        case warning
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
    public var code: String
    public var location: ValidationLocation?
    public var elementName: String?
    public var message: String

    public var slideIndex: Int? {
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

    public init(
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

    public init(
        severity: Severity,
        code: String,
        location: ValidationLocation?,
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

public struct ValidationReport: Sendable, Hashable, Codable, CustomStringConvertible {
    public var issues: [ValidationIssue]

    public init(issues: [ValidationIssue] = []) {
        self.issues = issues
    }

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

public enum OfficeError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case invalidArchive(String)
    case encryptedDocument(String)
    case legacyBinaryFormat(String)
    case malformedXML(part: String, reason: String)
    case missingRequiredPart(String)
    case securityLimitExceeded(String)
    case unsupportedMediaFormat(String)
    case validationFailed(ValidationReport)
    case ioError(String)

    public var description: String {
        switch self {
        case .invalidArchive(let detail):
            return "Invalid Office archive: \(detail)"
        case .encryptedDocument(let detail):
            return "Encrypted Office document: \(detail)"
        case .legacyBinaryFormat(let detail):
            return "Legacy binary Office format: \(detail)"
        case .malformedXML(let part, let reason):
            return "Malformed XML in \(part): \(reason)"
        case .missingRequiredPart(let part):
            return "Missing required OPC part: \(part)"
        case .securityLimitExceeded(let detail):
            return "Security limit exceeded: \(detail)"
        case .unsupportedMediaFormat(let detail):
            return "Unsupported media format: \(detail)"
        case .validationFailed(let report):
            return "Office validation failed:\n\(report.description)"
        case .ioError(let detail):
            return "I/O error: \(detail)"
        }
    }

    public var errorDescription: String? { description }
}

public struct SecurityLimits: Sendable, Hashable, Codable {
    public var maxArchiveSize: Int
    public var maxEntryUncompressedSize: Int
    public var maxTotalUncompressedSize: Int
    public var maxEntryCount: Int
    public var maxCompressionRatio: Int
    public var maxXMLDepth: Int
    public var maxXMLNodeCount: Int
    public var maxImageDimension: Int
    public var maxImagePixels: Int
    public var maxSlideCount: Int
    public var maxElementsPerSlide: Int

    public init(
        maxArchiveSize: Int = 512 * 1024 * 1024,
        maxEntryUncompressedSize: Int = 256 * 1024 * 1024,
        maxTotalUncompressedSize: Int = 1024 * 1024 * 1024,
        maxEntryCount: Int = 32_768,
        maxCompressionRatio: Int = 200,
        maxXMLDepth: Int = 64,
        maxXMLNodeCount: Int = 250_000,
        maxImageDimension: Int = 30_000,
        maxImagePixels: Int = 250_000_000,
        maxSlideCount: Int = 5_000,
        maxElementsPerSlide: Int = 5_000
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
    }

    public static let standard = SecurityLimits()
}
