import Foundation

/// What `OfficeDocument` needs of every document type. The types declare these methods as `public` themselves:
/// clients do not see members of a package protocol.
package protocol OfficeDocumentModel: Sendable {
    func pages() throws -> OfficePages
    /// The number of `pages()`, without building their content where the format allows it.
    func pageCount() throws -> Int
    func export(_ format: OfficeExportFormat) throws -> Data
}

extension Encodable {
    /// The whole model as the command line and the C interface export it.
    package func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
