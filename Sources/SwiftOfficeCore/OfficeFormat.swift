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
        let rootRels = relationships(for: "/")
        let exactStandard = rootRels.filter {
            $0.type == OPCRelationshipTypes.officeDocument
                || $0.type == "http://purl.oclc.org/ooxml/officeDocument/relationships/officeDocument"
        }
        let documents = exactStandard.isEmpty
            ? rootRels.filter { $0.type.hasSuffix("/officeDocument") }
            : exactStandard

        guard documents.count == 1,
              let main = documents.first,
              !main.isExternal,
              !Self.hasURIScheme(main.target) else {
            throw .invalidArchive("Expected a single internal officeDocument relationship")
        }
        let path = Self.resolveTarget(main.target, relativeTo: "/")
        guard path != "/", hasPart(path) else {
            throw .missingRequiredPart(path)
        }
        let type = contentType(forPart: path)
        guard let type, let variant = OfficePackageVariant.from(mainContentType: type) else {
            throw .invalidArchive("Unsupported Office main part content type")
        }
        return variant
    }

    /// Reject external, missing, ambiguous, and unsupported main document parts.
    /// Macro-enabled variants (`.docm`, `.dotm`, `.xlsm`, `.xltm`, `.pptm`, `.potm`, `.ppsm`)
    /// require `allowMacroAndTemplateVariants: true` (default is `false` for security);
    /// macro-free templates and slideshows (`.dotx`, `.xltx`, `.potx`, `.ppsx`) are allowed safely.
    public func officeFormat(allowMacroAndTemplateVariants: Bool = false) throws(OfficeError) -> OfficeFormat {
        let variant = try officeVariant()
        if variant.isMacroEnabled && !allowMacroAndTemplateVariants {
            throw .invalidArchive("Macro-enabled Office documents (\(variant.rawValue)) are rejected by default security policy")
        }
        return variant.baseFormat
    }

    /// Look up the effective content type for a normalized part path (case-insensitive per ECMA-376 Part 2).
    public func contentType(forPart path: String) -> String? {
        let norm = Self.normalizePartPath(path)
        if let exact = overrideContentTypes[norm] {
            return exact
        }
        if let key = Self.existingCaseInsensitiveKey(for: norm, in: overrideContentTypes) {
            return overrideContentTypes[key]
        }

        // Extract extension from final path segment, including dotfiles such as `/_rels/.rels` -> `"rels"`.
        let fileName: Substring
        if let slash = norm.lastIndex(of: "/") {
            fileName = norm[norm.index(after: slash)...]
        } else {
            fileName = norm[...]
        }
        guard let dot = fileName.lastIndex(of: ".") else {
            return nil
        }
        let ext = Self.stripLeadingDots(String(fileName[fileName.index(after: dot)...])).lowercased()
        guard !ext.isEmpty else {
            return nil
        }
        if let exactExt = defaultContentTypes[ext] {
            return exactExt
        }
        for (defExt, mime) in defaultContentTypes where Self.stripLeadingDots(defExt).lowercased() == ext {
            return mime
        }
        return nil
    }
}

extension SecurityLimits {
    /// Read from the local filesystem only. Check both the reported and actual byte count.
    package func readLocalFile(_ url: URL) throws(OfficeError) -> Data {
        guard url.isFileURL else { throw .ioError("A local file URL is required") }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                throw OfficeError.ioError("URL is not a regular local file")
            }
            if let size = values.fileSize, size > maxArchiveSize {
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
