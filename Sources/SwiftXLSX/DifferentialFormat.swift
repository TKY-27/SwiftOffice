import Foundation
import SwiftOfficeCore

/// What the `dxf` element of a conditional format says, with what `CellStyle` cannot: bold text or lines that it turns off,
/// patterns, gradients and settings that have no property. Changing a property changes only that part of the element.
struct DifferentialFormat: Sendable, Hashable, Codable {
    /// Its colors have digits, so that it means the same in another workbook.
    private let element: SwiftOfficeCore.XMLElement
    /// The style that the element was read as.
    let baseline: CellStyle

    private static let order = ["font": 10, "numFmt": 20, "fill": 30, "alignment": 40, "border": 50, "protection": 60, "extLst": 70]
    private static let sides = ["left": 10, "right": 20, "top": 30, "bottom": 40, "diagonal": 50, "vertical": 60, "horizontal": 70]

    init(_ dxf: SwiftOfficeCore.XMLElement, style: CellStyle, colors: ImportedColors) {
        element = dxf.withResolvedColors(colors)
        baseline = style
    }

    var isCoveredByStyle: Bool { Self.isCovered(element, by: baseline) }

    /// The element for `style`, which began as `baseline`. `original` is the element with the colors of its own workbook.
    func element(for style: CellStyle, original: SwiftOfficeCore.XMLElement? = nil) throws -> SwiftOfficeCore.XMLElement {
        var result = (original ?? element).applying(
            try SpreadsheetStyles.plainDXF(for: baseline), try SpreadsheetStyles.plainDXF(for: style), order: Self.order,
            nested: ["font": SpreadsheetSchemaOrder.font, "border": Self.sides]
        )
        result.name = "dxf"
        // In the extension, only the name of the element itself needed its prefix.
        let renamed = result
        result.attributes.removeAll { $0.isNamespaceDeclaration && !renamed.uses($0.localName) }
        return result
    }

    private static func isCovered(_ dxf: SwiftOfficeCore.XMLElement, by style: CellStyle) -> Bool {
        dxf.elementChildren.allSatisfy { part in
            switch part.localName {
            case "font": part.elementChildren.allSatisfy { isCovered(font: $0, by: style) }
            case "numFmt": style.numberFormat?.isEmpty == false
            case "fill": style.backgroundColor != nil && part.firstChild(localName: "patternFill").map {
                [nil, "solid"].contains($0[attribute: "patternType"])
            } ?? false
            case "border": part.attributes.isEmpty && part.elementChildren.allSatisfy {
                ["left", "right", "top", "bottom"].contains($0.localName) && !["none", nil].contains($0[attribute: "style"])
            }
            case "protection": true
            default: false
            }
        }
    }

    private static func isCovered(font property: SwiftOfficeCore.XMLElement, by style: CellStyle) -> Bool {
        let value = property[attribute: "val"]
        return switch property.localName {
        case "b", "i", "strike": [nil, "1", "true"].contains(value)
        case "u": [nil, "single"].contains(value)
        case "color": style.fontColor != nil
        case "sz": style.fontSize != nil
        case "name": style.fontName != nil
        default: false
        }
    }
}

extension SwiftOfficeCore.XMLElement {
    /// With digits instead of references to the theme or a palette, so that a sheet keeps its colors in another workbook.
    func withResolvedColors(_ colors: ImportedColors) -> Self {
        var copy = self
        // Colors 64 and 65 are those of the system.
        let hasIndex = self[attribute: "indexed"].flatMap(Int.init).map { $0 < 64 } ?? false
        if self[attribute: "theme"] != nil || hasIndex,
           let hex = SpreadsheetStyles.resolveColor(self, theme: colors.theme, indexed: colors.indexed)?.hexString {
            copy.attributes.removeAll { ["theme", "indexed", "tint"].contains($0.name) }
            copy[attribute: "rgb"] = "FF" + hex
        }
        copy.children = children.map { child in
            if case .element(let inner) = child {
                .element(inner.withResolvedColors(colors))
            } else {
                child
            }
        }
        return copy
    }
}
