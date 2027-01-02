import Foundation
import SwiftOfficeCore

package enum DrawingMLColorReader {
    /// A number of a file. Swift also reads `nan`, `inf` and `1e999`, which are none.
    static func number(_ text: String?) -> Double? { text.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }

    /// Normalize Strict percentages to the thousandths used by Transitional DrawingML.
    package static func percentageThousandths(_ text: String?) -> Double? {
        guard let text, text.hasSuffix("%") else { return number(text) }
        guard let percent = Double(text.dropLast()) else { return nil }
        let value = percent * 1_000
        return value.isFinite ? value : nil
    }

    package static func read(_ container: SwiftOfficeCore.XMLElement) -> OfficeColor? {
        for child in container.elementChildren {
            if let parsed = parseColorElement(child) {
                return parsed
            }
        }
        return nil
    }

    private static func parseColorElement(_ el: SwiftOfficeCore.XMLElement) -> OfficeColor? {
        let base: OfficeColor
        switch el.localName {
        case "srgbClr":
            guard let val = nonEmpty(el.attribute(localName: "val")), val.count == 6 else { return nil }
            base = .hex(val)
        case "sysClr":
            guard let name = nonEmpty(el.attribute(localName: "val")) else { return nil }
            let fallbackHex = name.lowercased().contains("window") && !name.lowercased().contains("text")
                ? "FFFFFF"
                : "000000"
            let last = nonEmpty(el.attribute(localName: "lastClr")) ?? fallbackHex
            base = .system(name: name, lastRGB: last.uppercased())
        case "schemeClr":
            guard let raw = nonEmpty(el.attribute(localName: "val")),
                  let sc = SchemeColor(rawValue: raw) else {
                return nil
            }
            base = .scheme(sc)
        case "prstClr":
            guard let name = nonEmpty(el.attribute(localName: "val")) else { return nil }
            base = .preset(name)
        case "scrgbClr":
            func channel(_ name: String) -> UInt8 {
                let light = (percentageThousandths(el.attribute(localName: name)) ?? 0) / 100_000
                return UInt8((RGBColor.sRGB(fromLinear: light) * 255).rounded())
            }
            base = .rgb(channel("r"), channel("g"), channel("b"))
        default:
            return nil
        }

        let transforms = parseColorTransforms(in: el)
        return transforms.isEmpty ? base : .modified(base, transforms)
    }

    private static func parseColorTransforms(in colorEl: SwiftOfficeCore.XMLElement) -> [ColorTransform] {
        var list: [ColorTransform] = []
        for child in colorEl.elementChildren {
            let value = child.attribute(localName: "val")
            guard let raw = child.localName == "hueOff" ? number(value) : percentageThousandths(value) else { continue }
            let pct = raw / 1_000.0
            switch child.localName {
            case "alpha": list.append(.alpha(pct))
            case "tint": list.append(.tint(pct))
            case "shade": list.append(.shade(pct))
            case "lumMod": list.append(.luminanceModulation(pct))
            case "lumOff": list.append(.luminanceOffset(pct))
            case "satMod": list.append(.saturationModulation(pct))
            case "satOff": list.append(.saturationOffset(pct))
            case "hueMod": list.append(.hueModulation(pct))
            case "hueOff": list.append(.hueOffset(raw / 60_000))
            case "alphaMod": list.append(.alphaModulation(pct))
            case "alphaOff": list.append(.alphaOffset(pct))
            default: break
            }
        }
        return list
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
