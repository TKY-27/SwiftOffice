import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftDOCX
import SwiftXLSX
import SwiftPPTX

/// Open a macro-free OOXML document without relying on a filename.
/// Switch on the case to edit with the format-specific model.
public enum OfficeDocument: OfficeDocumentModel {
    case word(WordDocument)
    case spreadsheet(Workbook)
    case presentation(Presentation)

    public init(contentsOf url: URL, limits: SecurityLimits = .standard) throws {
        try self.init(data: limits.readLocalFile(url), limits: limits)
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws {
        let package = try OPCPackage(data: data, limits: limits)
        switch try package.officeFormat() {
        case .docx: self = .word(try WordDocument(package: package, original: data, limits: limits))
        case .xlsx: self = .spreadsheet(try Workbook(package: package, limits: limits))
        case .pptx: self = .presentation(try Presentation(package: package, limits: limits))
        }
    }

    public var format: OfficeFormat {
        switch self {
        case .word: .docx
        case .spreadsheet: .xlsx
        case .presentation: .pptx
        }
    }

    /// Serialize to the original Office format.
    public func data() throws -> Data {
        switch self {
        case .word(let doc): try doc.data()
        case .spreadsheet(let book): try book.data()
        case .presentation(let deck): try deck.data()
        }
    }

    public func write(to url: URL) throws {
        guard url.isFileURL else { throw OfficeError.ioError("A local file URL is required") }
        switch self {
        case .word(let doc): try doc.write(to: url)
        case .spreadsheet(let book): try book.write(to: url)
        case .presentation(let deck): try deck.write(to: url)
        }
    }

    private var model: any OfficeDocumentModel {
        switch self {
        case .word(let doc): doc
        case .spreadsheet(let book): book
        case .presentation(let deck): deck
        }
    }

    public func pages() throws -> OfficePages { try model.pages() }
    public func export(_ format: OfficeExportFormat) throws -> Data { try model.export(format) }
}
