import Foundation

/// Office Open XML document families supported by SwiftOffice.
public enum OfficeFormat: String, Sendable, Codable, CaseIterable {
    case docx, xlsx, pptx

    public var mimeType: String {
        switch self {
        case .docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case .xlsx: OPCContentTypes.xlsx
        case .pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        }
    }

    public var mainPartContentType: String {
        mimeType + ".main+xml"
    }

    /// Identify a package by its main part, independent of filename or extension.
    public static func detect(
        in data: Data,
        allowMacroAndTemplateVariants: Bool = false,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Self {
        try OPCPackage(data: data, limits: limits).officeFormat(
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }
}

/// Exact OOXML package variant, distinguishing standard, template, and macro-enabled main parts.
public enum OfficePackageVariant: String, Sendable, Codable, CaseIterable {
    case docx, dotx, docm, dotm
    case xlsx, xltx, xlsm, xltm
    case pptx, potx, ppsx, pptm, potm, ppsm

    public var baseFormat: OfficeFormat {
        switch self {
        case .docx, .dotx, .docm, .dotm: return .docx
        case .xlsx, .xltx, .xlsm, .xltm: return .xlsx
        case .pptx, .potx, .ppsx, .pptm, .potm, .ppsm: return .pptx
        }
    }

    public var isMacroEnabled: Bool {
        switch self {
        case .docm, .dotm, .xlsm, .xltm, .pptm, .potm, .ppsm: return true
        default: return false
        }
    }

    public var isTemplate: Bool {
        switch self {
        case .dotx, .dotm, .xltx, .xltm, .potx, .potm: return true
        default: return false
        }
    }

    public var mainContentType: String {
        switch self {
        case .docx: return "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
        case .dotx: return "application/vnd.openxmlformats-officedocument.wordprocessingml.template.main+xml"
        case .docm: return "application/vnd.ms-word.document.macroEnabled.main+xml"
        case .dotm: return "application/vnd.ms-word.template.macroEnabledTemplate.main+xml"
        case .xlsx: return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
        case .xltx: return "application/vnd.openxmlformats-officedocument.spreadsheetml.template.main+xml"
        case .xlsm: return "application/vnd.ms-excel.sheet.macroEnabled.main+xml"
        case .xltm: return "application/vnd.ms-excel.template.macroEnabled.main+xml"
        case .pptx: return "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"
        case .potx: return "application/vnd.openxmlformats-officedocument.presentationml.template.main+xml"
        case .ppsx: return "application/vnd.openxmlformats-officedocument.presentationml.slideshow.main+xml"
        case .pptm: return "application/vnd.ms-powerpoint.presentation.macroEnabled.main+xml"
        case .potm: return "application/vnd.ms-powerpoint.template.macroEnabled.main+xml"
        case .ppsm: return "application/vnd.ms-powerpoint.slideshow.macroEnabled.main+xml"
        }
    }

    public static func from(mainContentType: String) -> Self? {
        allCases.first { $0.mainContentType.caseInsensitiveCompare(mainContentType) == .orderedSame }
    }
}

extension OPCPackage {
    /// Detect the exact OOXML package variant (including `.dotx`, `.xltx`, `.potx`, `.docm`, `.xlsm`, `.pptm`).
    public func officeVariant() throws(OfficeError) -> OfficePackageVariant {
        let documents = relationships(for: "/").filter {
            $0.type.hasSuffix("/officeDocument")
        }
        guard documents.count == 1, let main = documents.first, !main.isExternal else {
            throw .invalidArchive("Expected a single internal officeDocument relationship")
        }
        let path = Self.resolveTarget(main.target, relativeTo: "/")
        guard partData(path) != nil else { throw .missingRequiredPart(path) }
        let type = contentType(forPart: path)
        guard let type, let variant = OfficePackageVariant.from(mainContentType: type) else {
            throw .invalidArchive("Unsupported Office main part content type")
        }
        return variant
    }

    /// Reject external, missing, ambiguous, and unsupported main document parts.
    /// Macro-enabled variants require `allowMacroAndTemplateVariants: true` (default is `false` for security).
    public func officeFormat(allowMacroAndTemplateVariants: Bool = false) throws(OfficeError) -> OfficeFormat {
        let variant = try officeVariant()
        if variant.isMacroEnabled && !allowMacroAndTemplateVariants {
            throw .invalidArchive("Macro-enabled Office documents (\(variant.rawValue)) are rejected by default security policy")
        }
        if variant != .docx && variant != .xlsx && variant != .pptx && !allowMacroAndTemplateVariants {
            // Templates (.dotx, .xltx, .potx) and slideshows (.ppsx) are safe macro-free variants!
            if variant.isMacroEnabled {
                throw .invalidArchive("Macro-enabled Office documents (\(variant.rawValue)) are rejected by default")
            }
        }
        return variant.baseFormat
    }

    /// Look up the effective content type for a normalized part path (case-insensitive per ECMA-376 Part 2).
    public func contentType(forPart path: String) -> String? {
        let norm = Self.normalizePartPath(path)
        if let exact = overrideContentTypes[norm] {
            return exact
        }
        for (key, val) in overrideContentTypes where ZIPArchive.asciiEqualsIgnoreCase(key, norm) {
            return val
        }
        let ext = (norm as NSString).pathExtension.lowercased()
        return defaultContentTypes[ext]
    }
}

extension SecurityLimits {
    /// Read from the local filesystem only. Check both the reported and actual byte count.
    package func readLocalFile(_ url: URL) throws(OfficeError) -> Data {
        guard url.isFileURL else { throw .ioError("A local file URL is required") }
        do {
            if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxArchiveSize {
                throw OfficeError.securityLimitExceeded("File exceeds the archive byte limit")
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= maxArchiveSize else {
                throw OfficeError.securityLimitExceeded("File exceeds the archive byte limit")
            }
            return data
        } catch let error as OfficeError {
            throw error
        } catch {
            throw .ioError(error.localizedDescription)
        }
    }
}
