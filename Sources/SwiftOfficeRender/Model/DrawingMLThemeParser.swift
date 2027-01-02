import SwiftOfficeCore

/// Shared DrawingML theme elements. Missing slots keep the caller's document defaults.
package enum DrawingMLThemeParser {
    package static func palette(from scheme: XMLElement, defaults: ThemePalette = ThemePalette()) -> ThemePalette {
        var palette = defaults
        for slot in scheme.elementChildren {
            guard let color = DrawingMLColorReader.read(slot) else { continue }
            switch slot.localName {
            case "dk1": palette.dark1 = color
            case "lt1": palette.light1 = color
            case "dk2": palette.dark2 = color
            case "lt2": palette.light2 = color
            case "accent1": palette.accent1 = color
            case "accent2": palette.accent2 = color
            case "accent3": palette.accent3 = color
            case "accent4": palette.accent4 = color
            case "accent5": palette.accent5 = color
            case "accent6": palette.accent6 = color
            case "hlink": palette.hyperlink = color
            case "folHlink": palette.followedHyperlink = color
            default: break
            }
        }
        return palette
    }

    package static func fonts(from scheme: XMLElement, defaults: ThemeFonts = ThemeFonts()) -> ThemeFonts {
        var fonts = defaults
        if let major = scheme.firstChild(localName: "majorFont") {
            (fonts.major, fonts.majorScriptOverrides) = group(major)
        }
        if let minor = scheme.firstChild(localName: "minorFont") {
            (fonts.minor, fonts.minorScriptOverrides) = group(minor)
        }
        return fonts
    }

    private static func group(_ node: XMLElement) -> (FontSet, [String: String]) {
        func typeface(_ name: String) -> String? {
            guard let value = node.firstChild(localName: name)?.attribute(localName: "typeface"), !value.isEmpty else { return nil }
            return value
        }
        var overrides: [String: String] = [:]
        for font in node.children(localName: "font") {
            if let script = font.attribute(localName: "script"), !script.isEmpty,
               let name = font.attribute(localName: "typeface"), !name.isEmpty {
                overrides[script] = name
            }
        }
        let fonts = FontSet(latin: typeface("latin"), eastAsian: typeface("ea"), complexScript: typeface("cs"), symbol: typeface("sym"))
        return (fonts, overrides)
    }
}
