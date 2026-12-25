import Foundation
import SwiftOfficeCore

package enum DrawingMLColorReader {
    /// A number of a file. Swift also reads `nan`, `inf` and `1e999`, which are none.
    static func number(_ text: String?) -> Double? { text.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }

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
            let rRaw = number(el.attribute(localName: "r")) ?? 0
            let gRaw = number(el.attribute(localName: "g")) ?? 0
            let bRaw = number(el.attribute(localName: "b")) ?? 0
            let r = UInt8(clampedInt((rRaw / 100_000.0) * 255.0, min: 0, max: 255))
            let g = UInt8(clampedInt((gRaw / 100_000.0) * 255.0, min: 0, max: 255))
            let b = UInt8(clampedInt((bRaw / 100_000.0) * 255.0, min: 0, max: 255))
            base = .rgb(r, g, b)
        default:
            return nil
        }

        let transforms = parseColorTransforms(in: el)
        return transforms.isEmpty ? base : .modified(base, transforms)
    }

    private static func parseColorTransforms(in colorEl: SwiftOfficeCore.XMLElement) -> [ColorTransform] {
        var list: [ColorTransform] = []
        for child in colorEl.elementChildren {
            guard let raw = number(child.attribute(localName: "val")) else { continue }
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
