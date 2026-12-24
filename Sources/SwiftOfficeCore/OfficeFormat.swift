import Foundation
#if !os(WASI)
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#endif

/// What kind of document a file is, whatever its type: text from `.odt` or `.doc` is `word` as well. The raw value is the
/// extension of its usual file type.
public enum OfficeFormat: String, Sendable, Codable, CaseIterable {
    case word = "docx"
    case spreadsheet = "xlsx"
    case presentation = "pptx"

    /// MIME type of the plain document. Templates and macro files have others.
    public var mimeType: String {
        switch self {
        case .word: "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case .spreadsheet: OPCContentTypes.xlsx
        case .presentation: "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        }
    }

    package var mainPartContentType: String {
        mimeType + ".main+xml"
    }

    /// Finds the document family from the content, not from a file name. Templates count as their family.
    ///
    /// Recognizes Office Open XML only. Throws `OfficeError.wrongFileType` for other data, `.passwordRequired` for a
    /// file with a password, and `.macrosNotAllowed` for a macro file unless `allowMacros` is `true`.
    public static func detect(
        in data: Data,
        allowMacros: Bool = false,
        limits: SecurityLimits = .standard
    ) throws -> Self {
        try OPCPackage(data: data, limits: limits).officeFormat(
            allowMacros: allowMacros
        )
    }
}

/// The exact type of an Office Open XML file, named like its file extension: document, template, slide show (`pps`),
/// and the types that may contain macros (ending in `m`).
public enum OfficePackageVariant: String, Sendable, Codable, CaseIterable {
    case docx, dotx, docm, dotm
    case xlsx, xltx, xlsm, xltm
    case pptx, potx, ppsx, pptm, potm, ppsm

    public var baseFormat: OfficeFormat {
        switch self {
        case .docx, .dotx, .docm, .dotm: return .word
        case .xlsx, .xltx, .xlsm, .xltm: return .spreadsheet
        case .pptx, .potx, .ppsx, .pptm, .potm, .ppsm: return .presentation
        }
    }

    /// Whether this type may contain macros. It does not say that a file has any.
    public var isMacroEnabled: Bool {
        switch self {
        case .docm, .dotm, .xlsm, .xltm, .pptm, .potm, .ppsm: return true
        default: return false
        }
    }

    /// True for `dotx`, `xltx`, `potx` and their macro types. Slide shows are not templates.
    public var isTemplate: Bool {
        switch self {
        case .dotx, .dotm, .xltx, .xltm, .potx, .potm: return true
        default: return false
        }
    }

    private static let otherFormats: Set<String> = [
        "doc", "dot", "xls", "xlt", "xlsb", "ppt", "pps", "pot", "rtf", "odt", "ods", "odp", "csv", "tsv", "txt", "md", "json",
        "pdf", "html", "htm", "svg", "png", "jpg", "jpeg"
    ]

    /// The type to save for a file name: the one that it names, if it belongs to the same application, or this one when the
    /// name says nothing. Office does not open a file whose name and content differ.
    package func named(by url: URL) throws -> OfficePackageVariant {
        let ending = url.pathExtension.lowercased()
        let variant = Self(rawValue: ending)
        if let variant, variant.baseFormat == baseFormat { return variant }
        guard variant == nil, !Self.otherFormats.contains(ending) else {
            throw OfficeError.unsupportedConversion(
                "'\(url.lastPathComponent)' names another format than \(rawValue). Use OfficeDocument.convert(to:) for that."
            )
        }
        return self
    }

    package var mainContentType: String {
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

    /// The type for the content type of a main part, ignoring case, or `nil` when it is unknown.
    public static func from(mainContentType: String) -> Self? {
        allCases.first { ZIPArchive.asciiEqualsIgnoreCase($0.mainContentType, mainContentType) }
    }
}

extension OPCPackage {
    /// Detect the exact OOXML package variant (including `.dotx`, `.xltx`, `.potx`, `.docm`, `.xlsm`, `.pptm`).
    package func officeVariant() throws(OfficeError) -> OfficePackageVariant {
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
            throw .damaged("Expected a single internal officeDocument relationship")
        }
        let path = Self.resolveTarget(main.target, relativeTo: "/")
        guard path != "/", hasPart(path) else {
            throw .missingPart(path)
        }
        let type = contentType(forPart: path)
        guard let type, let variant = OfficePackageVariant.from(mainContentType: type) else {
            throw .wrongFileType("Unsupported Office main part content type")
        }
        return variant
    }

    /// Returns `true` when any OPC part path, content type, or relationship carries VBA or XLM macro payloads.
    package func containsMacroPayloadPartsOrRelationships() -> Bool {
        for rawPath in partPaths {
            let lower = ZIPArchive.asciiLowercased(rawPath)
            if lower.hasSuffix("/vbaproject.bin")
                || lower == "vbaproject.bin"
                || lower.contains("vbaproject")
                || lower.hasSuffix("/vbadata.xml")
                || lower == "vbadata.xml"
                || lower.contains("/macrosheets/")
                || lower.hasPrefix("macrosheets/") {
                return true
            }
            if let mime = contentType(forPart: rawPath) {
                let lowerMime = ZIPArchive.asciiLowercased(mime)
                if lowerMime.contains("application/vnd.ms-office.vbaproject")
                    || lowerMime.contains("vbaproject")
                    || lowerMime.contains("macrosheet") {
                    return true
                }
            }
        }
        for mime in overrideContentTypes.values.map(ZIPArchive.asciiLowercased)
            + defaultContentTypes.values.map(ZIPArchive.asciiLowercased) {
            if mime.contains("application/vnd.ms-office.vbaproject")
                || mime.contains("vbaproject")
                || mime.contains("macrosheet") {
                return true
            }
        }
        for relList in relationshipsByPart.values {
            for rel in relList {
                let lowerType = ZIPArchive.asciiLowercased(rel.type)
                let lowerTarget = ZIPArchive.asciiLowercased(rel.target)
                if lowerType.contains("vbaproject")
                    || lowerType.contains("xlmacrosheet")
                    || lowerType.contains("macrosheet")
                    || lowerTarget.contains("vbaproject.bin")
                    || lowerTarget.contains("vbadata.xml")
                    || lowerTarget.contains("macrosheets/") {
                    return true
                }
            }
        }
        return false
    }

    /// Office refuses a macro-free file that contains macros, so they are removed when the type changes to one.
    /// Excel 4 macro sheets stay, because they are sheets of the workbook.
    package mutating func removeMacros(savingAs variant: OfficePackageVariant) {
        guard !variant.isMacroEnabled, containsMacroPayloadPartsOrRelationships() else { return }
        func isVBA(_ text: String?) -> Bool {
            let lower = ZIPArchive.asciiLowercased(text ?? "")
            return lower.contains("vbaproject") || lower.contains("vbadata")
        }
        for path in Array(partPaths) where isVBA(path) || isVBA(contentType(forPart: path)) { removePart(path) }
        for source in Array(relationshipsByPart.keys) {
            relationshipsByPart[source]?.removeAll { isVBA($0.type) || isVBA($0.target) }
        }
        for (ext, mime) in defaultContentTypes where isVBA(mime) {
            defaultContentTypes[ext] = "application/octet-stream"
        }
    }

    /// Reject external, missing, ambiguous, unsupported, and policy-blocked macro packages.
    package func officeFormat(allowMacros: Bool = false) throws(OfficeError) -> OfficeFormat {
        let variant = try officeVariant()
        if !allowMacros {
            if variant.isMacroEnabled {
                throw .macrosNotAllowed(
                    "Macro-enabled Office documents (\(variant.rawValue)) are rejected by default policy"
                )
            }
            if containsMacroPayloadPartsOrRelationships() {
                throw .macrosNotAllowed(
                    "Smuggled VBA or macro-sheet payload detected in Office package"
                )
            }
        }
        return variant.baseFormat
    }

    /// Look up the effective content type for a normalized part path (case-insensitive per ECMA-376 Part 2).
    package func contentType(forPart path: String) -> String? {
        let norm = Self.normalizePartPath(path)
        if let exact = overrideContentTypes[norm] {
            return exact
        }
        if let key = Self.existingCaseInsensitiveKey(for: norm, in: overrideContentTypes) {
            return overrideContentTypes[key]
        }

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
    /// Read from the local filesystem only, resolving symlinks and rejecting FIFOs/devices/oversized targets first.
    package func readLocalFile(_ url: URL) throws(OfficeError) -> Data {
        guard url.isFileURL else { throw .invalidArgument("A local file URL is required") }
        guard maxArchiveSize >= 0 else {
            throw .limitExceeded("File exceeds the archive byte limit")
        }
        #if os(WASI)
        throw .fileAccess("Local file system reads are disabled on WASI targets")
        #else
        let resolved = url.resolvingSymlinksInPath()
        try validateResolvedRegularFile(resolved)
        do {
            #if os(Windows)
            let data = try Data(contentsOf: resolved)
            #else
            let data = try Data(contentsOf: resolved, options: .mappedIfSafe)
            #endif
            guard data.count <= maxArchiveSize else {
                throw OfficeError.limitExceeded("File exceeds the archive byte limit")
            }
            return data
        } catch let error as OfficeError {
            throw error
        } catch {
            throw .fileAccess("Cannot read '\(resolved.path)'", error)
        }
        #endif
    }

    #if !os(WASI)
    private func validateResolvedRegularFile(_ resolved: URL) throws(OfficeError) {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        var st = stat()
        guard stat(resolved.path, &st) == 0 else {
            throw .fileAccess("Cannot read '\(resolved.path)': \(String(cString: strerror(errno)))", errno: errno)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw .fileAccess("URL is not a regular local file")
        }
        let byteSize = UInt64(max(0, st.st_size))
        if byteSize > UInt64(maxArchiveSize) {
            throw .limitExceeded("File exceeds the archive byte limit")
        }
        #else
        do {
            let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if let isRegular = values.isRegularFile {
                if !isRegular {
                    throw OfficeError.fileAccess("URL is not a regular local file")
                }
            } else {
                let attrs = try FileManager.default.attributesOfItem(atPath: resolved.path)
                if (attrs[.type] as? FileAttributeType) != .typeRegular {
                    throw OfficeError.fileAccess("URL is not a regular local file")
                }
            }
            if let size = values.fileSize {
                if size > maxArchiveSize {
                    throw OfficeError.limitExceeded("File exceeds the archive byte limit")
                }
            } else {
                let attrs = try FileManager.default.attributesOfItem(atPath: resolved.path)
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                if size > UInt64(maxArchiveSize) {
                    throw OfficeError.limitExceeded("File exceeds the archive byte limit")
                }
            }
        } catch let error as OfficeError {
            throw error
        } catch {
            throw .fileAccess("Cannot read '\(resolved.path)'", error)
        }
        #endif
    }
    #endif
}
