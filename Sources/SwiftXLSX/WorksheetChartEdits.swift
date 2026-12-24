import SwiftOfficeCore
import SwiftOfficeRender

extension Workbook {
    /// Patch the existing chart part in place so its drawing, relationships and style parts survive.
    mutating func applyChartEdits(to package: inout OPCPackage) throws {
        guard source != nil else { return }
        var written = Set<String>()
        for sheet in sheets where !sheet.drawings.isEmpty {
            // Only the first of several copies of a sheet keeps its parts. The others get charts of their own.
            guard let path = sheet.sourcePath, written.insert(path).inserted, let previous = source?.originals[path]?.drawings,
                  previous.count <= sheet.drawings.count else { continue }
            for (i, old) in previous.enumerated() {
                let item = sheet.drawings[i]
                guard let chart = item.chartPath, chart == old.chartPath, let xml = item.chartXML,
                      xml != old.chartXML, item.samePlacement(as: old), !item.isAuthored else { continue }
                if case .chart(let model) = item.content, let value = model.series.lazy.compactMap({ $0.color?.invalidValue }).first {
                    throw OfficeError.invalidContent(OfficeColor.message(forInvalid: value), code: "XLSX_INVALID_COLOR")
                }
                try package.setXMLPart(chart, contentType: nil, document: SwiftOfficeCore.XMLDocument(root: xml))
                source?.originals[path]?.drawings[i] = item
            }
        }
    }
}
