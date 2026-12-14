import Foundation

/// Output for one page or a whole document.
public enum OfficeExportFormat: Sendable, Equatable {
    case svg
    case html
    case markdown(includeNotes: Bool = false)
    case plainText(includeNotes: Bool = false)
    case json
    case pdf
    /// Pixels per point. A widescreen slide at scale 2 is 1920 × 1080.
    case png(scale: Double = 2)
    case jpeg(scale: Double = 2, quality: Double = 0.9)

    public var fileExtension: String {
        switch self {
        case .svg: "svg"
        case .html: "html"
        case .markdown: "md"
        case .plainText: "txt"
        case .json: "json"
        case .pdf: "pdf"
        case .png: "png"
        case .jpeg: "jpg"
        }
    }
}

public enum OfficeExportError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case pageOutOfRange(Int)
    case emptyDocument
    case singlePageRequired
    case invalidPageSize
    case invalidImageSize
    case invalidQuality
    case sceneTooComplex
    case unsupportedFormat
    case unsupportedOnPlatform(String)
    case encodingFailed
    case localDirectoryRequired

    public var description: String {
        switch self {
        case .pageOutOfRange(let index):
            return "Page index \(index) is out of range."
        case .emptyDocument:
            return "Cannot export an empty document."
        case .singlePageRequired:
            return "Single-page export is required for this format."
        case .invalidPageSize:
            return "Page dimensions must be positive."
        case .invalidImageSize:
            return "Rendered image dimensions are outside supported bounds."
        case .invalidQuality:
            return "JPEG compression quality must be between 0.0 and 1.0."
        case .sceneTooComplex:
            return "Page scene complexity exceeds safety limits."
        case .unsupportedFormat:
            return "Export format is not supported for this target."
        case .unsupportedOnPlatform(let message):
            return message
        case .encodingFailed:
            return "Failed to encode exported output."
        case .localDirectoryRequired:
            return "Export destination must be a local file directory URL."
        }
    }

    public var errorDescription: String? {
        description
    }
}

// MARK: - Hyperlink Sanitization

package enum HyperlinkSanitizer {
    private static let allowedSchemes: Set<String> = ["http", "https", "mailto"]
    private static let blockedSchemePrefixes: [String] = [
        "file:", "smb:", "javascript:", "vbscript:", "data:", "ms-msdt:"
    ]

    package static func isBlockedOrUnsafeExternalURI(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed.hasPrefix("\\\\") || trimmed.hasPrefix("//") {
            return true
        }
        let compactLower = String(trimmed.unicodeScalars.filter { $0.value > 0x20 }).lowercased()
        if compactLower.hasPrefix("\\\\") || compactLower.hasPrefix("//") {
            return true
        }
        for blocked in blockedSchemePrefixes where compactLower.hasPrefix(blocked) {
            return true
        }
        guard let colon = compactLower.firstIndex(of: ":") else {
            return true
        }
        let scheme = String(compactLower[..<colon])
        return !allowedSchemes.contains(scheme)
    }

    package static func safeExternalURLString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isBlockedOrUnsafeExternalURI(trimmed) else {
            return nil
        }
        for scalar in trimmed.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            return nil
        }
        guard let colon = trimmed.firstIndex(of: ":") else {
            return nil
        }
        let scheme = trimmed[..<colon].lowercased()
        guard allowedSchemes.contains(scheme) else {
            return nil
        }
        if scheme == "http" || scheme == "https" {
            let remainder = trimmed[trimmed.index(after: colon)...]
            guard remainder.hasPrefix("//"), remainder.dropFirst(2).first != nil else {
                return nil
            }
        }
        if URL(string: trimmed) != nil {
            return trimmed
        }
        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           URL(string: encoded) != nil {
            return encoded
        }
        return nil
    }

    package static func safeExternalURL(_ raw: String) -> URL? {
        safeExternalURLString(raw).flatMap(URL.init(string:))
    }

    package static func svgHref(for hyperlink: SlideHyperlink) -> String? {
        switch hyperlink {
        case .url(let raw, _):
            return safeExternalURLString(raw)
        case .slide(let slideID, _):
            let clean = slideID.rawValue.filter {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
            }
            return clean.isEmpty ? nil : "#slide-\(clean)"
        case .nextSlide:
            return "#next-slide"
        case .previousSlide:
            return "#previous-slide"
        case .firstSlide:
            return "#first-slide"
        case .lastSlide:
            return "#last-slide"
        }
    }
}
