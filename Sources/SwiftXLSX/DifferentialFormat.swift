import Foundation
import SwiftOfficeCore

/// What the `dxf` element of a conditional format says beyond a `CellStyle`: bold text or lines that it turns off, patterns,
/// gradients and settings that have no property.
///
/// Each part of the element counts until the properties for it change. A new color for the background keeps the font.
struct DifferentialFormat: Sendable, Hashable, Codable {
    /// Its colors have digits, so that it means the same in another workbook.
    private let element: SwiftOfficeCore.XMLElement
    /// The style that the element was read as.
    private let baseline: CellStyle

    /// In the order of `CT_Dxf`.
    private static let parts = ["font", "numFmt", "fill", "alignment", "border", "protection", "extLst"]

    /// `nil` if the style says it all.
    init?(_ dxf: SwiftOfficeCore.XMLElement, style: CellStyle, theme: [String], indexed: [String]) {
        guard !Self.isCovered(dxf, by: style) else { return nil }
        element = dxf.withResolvedColors(theme: theme, indexed: indexed)
        baseline = style
    }

    /// The part with this name, unless `style` differs there from what was read.
    func part(_ name: String, for style: CellStyle) -> SwiftOfficeCore.XMLElement? {
        isCurrent(name, for: style) ? element.firstChild(localName: name) : nil
    }

    /// The element for `style`. `generated` has the parts that its properties give.
    func merged(with generated: [SwiftOfficeCore.XMLElement], for style: CellStyle) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("dxf", elements: Self.parts.compactMap { name in
            isCurrent(name, for: style) ? element.firstChild(localName: name) : generated.first { $0.localName == name }
        })
    }

    private func isCurrent(_ part: String, for style: CellStyle) -> Bool {
        switch part {
        case "font": style.fontSnapshot == baseline.fontSnapshot
        case "numFmt": style.numberFormat == baseline.numberFormat
        case "fill": style.backgroundColor == baseline.backgroundColor
        case "border": style.snapshot.borders == baseline.snapshot.borders
        case "protection": style.protection == baseline.protection
        default: true
        }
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
    func withResolvedColors(theme: [String], indexed: [String] = SpreadsheetStyles.defaultIndexedPalette) -> Self {
        var copy = self
        // Colors 64 and 65 are those of the system.
        let hasIndex = self[attribute: "indexed"].flatMap(Int.init).map { $0 < 64 } ?? false
        if self[attribute: "theme"] != nil || hasIndex,
           let hex = SpreadsheetStyles.resolveColor(self, theme: theme, indexed: indexed)?.hexString {
            copy.attributes.removeAll { ["theme", "indexed", "tint"].contains($0.name) }
            copy[attribute: "rgb"] = "FF" + hex
        }
        copy.children = children.map { child in
            if case .element(let inner) = child {
                .element(inner.withResolvedColors(theme: theme, indexed: indexed))
            } else {
                child
            }
        }
        return copy
    }
}
