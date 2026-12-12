import Foundation

/// Macro-free Office Open XML document types supported by SwiftOffice.
public enum OfficeFormat: String, Sendable, Codable, CaseIterable {
    case docx, xlsx, pptx

    public var mimeType: String {
        switch self {
        case .docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case .xlsx: OPCContentTypes.xlsx
        case .pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        }
    }

    /// Identify a package by its main part, independent of filename or extension.
    public static func detect(in data: Data, limits: SecurityLimits = .standard) throws(OfficeError) -> Self {
        try OPCPackage(data: data, limits: limits).officeFormat()
    }
}

extension OPCPackage {
    /// Reject external, missing, ambiguous and unsupported main document parts.
    public func officeFormat() throws(OfficeError) -> OfficeFormat {
        let documents = relationships(for: "/").filter { $0.type.hasSuffix("/officeDocument") }
        guard documents.count == 1, let main = documents.first, !main.isExternal else {
            throw .invalidArchive("Expected a single internal officeDocument relationship")
        }
        let path = Self.resolveTarget(main.target, relativeTo: "/")
        guard partData(path) != nil else { throw .missingRequiredPart(path) }
        let type = overrideContentTypes[path] ?? defaultContentTypes[(path as NSString).pathExtension.lowercased()]
        guard let type, let format = OfficeFormat.allCases.first(where: { type == $0.mimeType + ".main+xml" }) else {
            throw .invalidArchive("Unsupported Office main part content type")
        }
        return format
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
