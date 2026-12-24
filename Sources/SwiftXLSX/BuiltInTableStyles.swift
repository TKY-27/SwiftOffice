import Foundation
import SwiftOfficeCore

/// The table and pivot table styles that every version of Excel has, from the presets published with ECMA-376.
enum BuiltInTableStyles {
    /// One line per group of styles that differ in the accent colour only:
    /// `family first-last accent accentsPerStyle|part=formatting; ...`.
    ///
    /// Parts: `W`hole table, `H`eader row, `T`otal row, `F`irst and `L`ast column, first and second row (`r`, `R`) and
    /// column (`c`, `C`) stripe, first and second subtotal row (`s`, `S`), first and second row subheading (`p`, `P`).
    /// Formatting: `b`old, font `c`olour, `f`ill, and borders as style, colour and sides: `t`hin, `m`edium, thic`k`,
    /// `d`ouble; `t`op, `b`ottom, `l`eft, `r`ight, `h`orizontal and `v`ertical lines inside.
    /// Colours: the index in the theme with a tint in percent; `A` and `B` are the accents of the style.
    private static let groups = """
    PivotStyleDark 1-1 0 1|W=c1 f0-25 t0-15:h; H=b c0 f1+50 t0:b t1+50:h; T=b c0 f1+50; R=f0-35; C=t0-15:lr; s=b c1 t0-35:b; \
    p=b c1 f0-15 t0-35:bt; P=b c1
    PivotStyleDark 2-7 4 1|W=c1 fA+60 tA+80:h; H=b c0 fA-50 tA:b tA-50:h; T=b c0 fA-50; R=fA+40; C=tA+80:lr; s=b c1 tA+80:b; \
    p=b c1 fA+80 tA+40:bt; P=b c1
    PivotStyleDark 8-8 0 1|W=c1 f0-15 m1+50:blrt; H=b c0 f1+25; T=b c0 f1+25; R=t0-25:bt; c=t0-45:lr; C=t0-45:lr; s=b c1 f0-25; \
    p=b c1 f0-25 m0-15:b; P=b c1
    PivotStyleDark 9-14 4 1|W=c1 fA+80 m1+50:blrt; H=b c0 f1+25; T=b c0 f1+25; R=tA+60:bt; c=tA+40:lr; C=tA+40:lr; s=b c1 fA+60; \
    p=b c1 fA+60 mA+80:b; P=b c1
    PivotStyleDark 15-15 4 1|W=c0-15 f0-45; H=b c0 f1; T=b c0 f1; r=t0-35:bt; c=t0-25:lr; s=b c0; p=b c0 f1+50 tA+80:b; P=b c0
    PivotStyleDark 16-21 4 1|W=cA+80 fA; H=b c0 f1; T=b c0 f1; r=tA+40:bt; c=tA+40:lr; s=b c0; p=b c0 fA-25; P=b c0
    PivotStyleDark 22-22 0 1|W=c0-15 f0-50 t0:v; H=f1+50 m0:b; T=b c0 m0:t; F=f1+50; R=f0-45; C=f0-45; s=b c0-15; S=b c1; p=b c0; \
    P=b c0
    PivotStyleDark 23-28 4 1|W=cA+80 fA t0:v; H=fA-25 m0:b; T=b c0 m0:t; F=fA-25; R=fA+40; C=fA+40; s=cA+80; S=b c0; p=b c0; P=b c0
    PivotStyleLight 1-1 0 1|W=c1 t0-15:h; H=b c1 t1+50:bt; T=b c1 f0 t1+50:bt; r=f0-15 t0-35:bt; c=f0-15 t0-35:bhlrtv; s=b c1; \
    S=b c1+50; p=b c1; P=b c1+50
    PivotStyleLight 2-2 4 1|W=c1 tA+80:h; H=b c1 tA:bt; T=b c1 f0 tA:bt; r=fA+80 tA+60:bt; c=fA+80 tA+60:bhlrtv; s=b c1; S=cA; \
    p=b c1; P=cA
    PivotStyleLight 3-7 5 1|W=c1 tA+80:h; H=b c1 tA:bt; T=b c1 f0 tA:bt; r=fA+80 tA+60:bt; c=fA+80 tA+60:bhlrtv; s=b c1; S=b cA; \
    p=b c1; P=b cA
    PivotStyleLight 8-8 0 1|W=c1 t0-15:h; H=b c1 m1+50:blrt t0:h; T=b c1 m1+50:blrt; F=t1+50:r; r=t0-35:blrt; c=t0-45:blrt; \
    s=b c1 f0-15 t0-35:bt; S=b c1; p=b c1 f0-15 t0:b; P=b c1
    PivotStyleLight 9-14 4 1|W=cA-25 tA+80:h; H=b c1 mA:blrt t0:h; T=b c1 mA:blrt; F=tA:r; r=tA+60:blrt; c=tA:blrt; \
    s=b c1 fA+80 tA+60:bt; S=b c1; p=b c1 fA+80 t0:b; P=b c1
    PivotStyleLight 15-15 0 1|H=b c1 f0-15 t0-35:b; T=b c1 f0-15 t0-35:t; r=f0-15; c=f0-15 t0-25:lr; s=b c1 t1+50:bt; S=b c1; \
    p=b c1 t0-35:b; P=b c1
    PivotStyleLight 16-21 4 1|H=b c1 fA+80 tA+40:b; T=b c1 fA+80 tA+40:t; r=f0-15; c=f0-15 t0-25:lr; s=b c1 tA:bt; S=b c1; \
    p=b c1 tA+40:b; P=b c1
    PivotStyleLight 22-22 0 1|W=c1 t1+50:blrtv; H=b c1 t1+50:b; T=b c1 t1+50:t; F=b c1; r=f0-15 t1+50:bt; c=f0-15; s=b c1; S=b c1
    PivotStyleLight 23-28 4 1|W=cA-25 tA:blrtv; H=cA-25 tA:b; T=cA-25 tA:t; F=cA-25; r=fA+80 t1+50:bt; c=fA+80; s=cA-25; S=cA-25
    PivotStyleMedium 1-1 0 1|W=c1 t0-15:h; H=c0 f1+50 t1+50:h; T=b c1 d1+50:t; r=t1+50:bht; c=t1+50:lr; s=b c0 f0-35; \
    S=b c1 f0-15; p=c0 f0-35 t0-15:bh; P=f0-15 t0-15:b
    PivotStyleMedium 2-7 4 1|W=c1 tA+80:h; H=c0 fA-25 tA-25:h; T=b c1 dA-25:t; r=tA-25:bht; c=tA-25:lr; s=b c0 fA+40; \
    S=b c1 f0-15; p=c0 fA+40 tA+80:b tA+40:h; P=fA+80 tA:b
    PivotStyleMedium 8-8 0 1|W=c1; H=b c0 f1+50 m1+50:t; T=b c1 t1:t m1+50:b; r=t0-25:bht; c=m0-15:lr; s=b c1 f0-25; S=b c1; \
    p=b c1 f0-15; P=b c1
    PivotStyleMedium 9-14 4 1|W=c1; H=b c0 fA mA-25:t; T=b c1 tA-25:t mA-25:b; r=tA+40:bht; c=tA+40:lr; s=b c1 fA+60; S=b c1; \
    p=b c1 fA+80; P=b c1
    PivotStyleMedium 15-15 0 1|W=c1 f0-5 t0-15:lrv; H=c0 f1; T=c0 f1; r=f0-15 t0-25:bt; c=f0-15 t0-25:lr; s=b c1 t0-25:b; \
    S=b c1+50; p=b c1; P=b c1+50
    PivotStyleMedium 16-21 4 1|W=c1 fA+80 tA+60:lrv; H=c0 f1; T=c0 f1; r=fA+80 tA+60:bt; c=fA+80 tA+60:lr; s=b c1 tA+60:b; \
    S=b c1+50; p=b c1; P=b c1+50
    PivotStyleMedium 22-22 0 1|W=c1+50 f0-15 t0:v; H=b c1+50 t0:b; T=b c1+50; F=b c1+50 f0-25; R=f0-25; C=f0-25; s=b c1; S=b c1; \
    p=b c1
    PivotStyleMedium 23-28 4 1|W=cA-25 fA+80 t0:v; H=b cA-25 t0:b; T=b cA-25; F=b cA-25 fA+60; R=fA+60; C=fA+60; s=b c1; S=b c1; \
    p=b c1
    TableStyleDark 1-1 0 1|W=c0 f1+45; H=b c0 f1 m0:b; T=b c0 f1+15 m0:t; F=b c0 f1+25 m0:r; L=b c0 f1+25 m0:l; r=f1+25; c=f1+25
    TableStyleDark 2-7 4 1|W=c0 fA; H=b c0 f1 m0:b; T=b c0 fA-50 m0:t; F=b c0 fA-25 m0:r; L=b c0 fA-25 m0:l; r=fA-25; c=fA-25
    TableStyleDark 8-8 0 1|W=f0-15; H=c0 f1; T=b c1 d1:t; F=b c1; L=b c1; r=f0-35; c=f0-35
    TableStyleDark 9-11 4 2|W=fA+80; H=c0 fB; T=b c1 d1:t; F=b c1; L=b c1; r=fA+60; c=fA+60
    TableStyleLight 1-1 0 1|W=c1 t1:bt; H=b c1 t1:b; T=b c1 t1:t; F=b c1; L=b c1; r=f0-15; c=f0-15
    TableStyleLight 2-7 4 1|W=cA-25 tA:bt; H=b cA-25 tA:b; T=b cA-25 tA:t; F=b cA-25; L=b cA-25; r=fA+80; c=fA+80
    TableStyleLight 8-8 0 1|W=c1 t1:blrt; H=b c0 f1; T=b c1 d1:t; F=b c1; L=b c1; r=t1:t; R=t1:t; c=t1:l; C=t1:l
    TableStyleLight 9-14 4 1|W=c1 tA:blrt; H=b c0 fA; T=b c1 dA:t; F=b c1; L=b c1; r=tA:t; R=tA:t; c=tA:l; C=tA:l
    TableStyleLight 15-15 0 1|W=c1 t1:bhlrtv; H=b c1 m1:b; T=b c1 d1:t; F=b c1; L=b c1; r=f0-15; c=f0-15
    TableStyleLight 16-21 4 1|W=c1 tA:bhlrtv; H=b c1 mA:b; T=b c1 dA:t; F=b c1; L=b c1; r=fA+80; c=fA+80
    TableStyleMedium 1-1 0 1|W=c1 t1:bhlrt; H=b c0 f1; T=b c1 d1:t; F=b c1; L=b c1; r=f0-15; c=f0-15
    TableStyleMedium 2-7 4 1|W=c1 tA+40:bhlrt; H=b c0 fA; T=b c1 dA:t; F=b c1; L=b c1; r=fA+80; c=fA+80
    TableStyleMedium 8-8 0 1|W=c1 f0-15 t0:hv; H=b c0 f1 k0:b; T=b c0 f1 k0:t; F=b c0 f1; L=b c0 f1; r=f0-35; c=f0-35
    TableStyleMedium 9-14 4 1|W=c1 fA+80 t0:hv; H=b c0 fA k0:b; T=b c0 fA k0:t; F=b c0 fA; L=b c0 fA; r=fA+60; c=fA+60
    TableStyleMedium 15-15 0 1|W=c1 t1:hlrv m1:bt; H=b c0 f1 m1:b; T=d1:t; F=b c0 f1; L=b c0 f1; r=f0-15; c=f0-15
    TableStyleMedium 16-21 4 1|W=c1 m1:bt; H=b c0 fA m1:b; T=d1:t; F=b c0 fA; L=b c0 fA; r=f0-15; c=f0-15
    TableStyleMedium 22-22 0 1|W=c1 f0-15 t1:bhlrtv; H=b c1; T=b c1 m1:t; F=b c1; L=b c1; r=f0-35; c=f0-35
    TableStyleMedium 23-28 4 1|W=c1 fA+80 tA+40:bhlrtv; H=b c1; T=b c1 mA:t; F=b c1; L=b c1; r=fA+60; c=fA+60
    """

    static func style(named name: String, palette: [String]) -> TableStyleDefinition? {
        let family = name.prefix { !$0.isNumber }
        guard name.hasPrefix("TableStyle") || name.hasPrefix("PivotStyle"),
              let number = Int(name.dropFirst(family.count)) else { return nil }
        for group in groups.split(separator: "\n") where group.hasPrefix(family + " ") {
            let halves = group.split(separator: "|", maxSplits: 1)
            let head = halves[0].split { $0 == " " || $0 == "-" }.dropFirst().compactMap { Int($0) }
            guard halves.count == 2, head.count == 4, (head[0]...head[1]).contains(number) else { continue }
            let accent = head[2] + (number - head[0]) * head[3]
            return definition(halves[1], accent: accent, palette: palette)
        }
        return nil
    }

    private static func definition(_ text: Substring, accent: Int, palette: [String]) -> TableStyleDefinition {
        func color(_ code: Substring) -> OfficeColor? {
            let index = switch code.first {
            case "A": accent
            case "B": accent + 1
            default: code.first?.wholeNumberValue ?? 1
            }
            let tint = (Double(code.dropFirst()) ?? 0) / 100
            return SpreadsheetStyles.resolveColor(
                SwiftOfficeCore.XMLElement("color", [("theme", String(index)), ("tint", String(tint))]), theme: palette
            )
        }
        var definition = TableStyleDefinition()
        for part in text.split(separator: ";") {
            let pair = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            guard pair.count == 2, let name = pair[0].first, let region = TableStyleRegion(rawValue: String(name)) else { continue }
            if let size = Int(pair[0].dropFirst()) { definition.stripeSizes[region] = size }
            var format = TableStyleFormat()
            for item in pair[1].split(separator: " ") {
                let value = item.dropFirst()
                switch item.first {
                case "b": format.isBold = true
                case "c": format.fontColor = color(value)
                case "f": format.fillColor = color(value)
                default:
                    let halves = value.split(separator: ":")
                    guard halves.count == 2 else { continue }
                    let style: CellBorderLineStyle = switch item.first {
                    case "m": .medium
                    case "k": .thick
                    case "d": .double
                    default: .thin
                    }
                    let edge = CellBorderEdge(style: style, color: color(halves[0]))
                    for side in halves[1] { format.setEdge(edge, side: side) }
                }
            }
            definition.formats[region] = format
        }
        return definition
    }
}
