import Foundation
import SwiftOfficeCore

/// The theme part (`theme1.xml`) that presentations and new workbooks are saved with.
package enum ThemePart {
    package static let contentType = "application/vnd.openxmlformats-officedocument.theme+xml"

    package static func document(_ theme: Theme) -> SwiftOfficeCore.XMLDocument {
        let palette = theme.palette
        let themeName = theme.name.isEmpty ? "Office" : theme.name
        let clrScheme = SwiftOfficeCore.XMLElement(
            "a:clrScheme",
            [("name", themeName)],
            elements: [
                SwiftOfficeCore.XMLElement("a:dk1", [], elements: [DrawingMLChartWriter.colorElement(palette.dark1)]),
                SwiftOfficeCore.XMLElement("a:lt1", [], elements: [DrawingMLChartWriter.colorElement(palette.light1)]),
                SwiftOfficeCore.XMLElement("a:dk2", [], elements: [DrawingMLChartWriter.colorElement(palette.dark2)]),
                SwiftOfficeCore.XMLElement("a:lt2", [], elements: [DrawingMLChartWriter.colorElement(palette.light2)]),
                SwiftOfficeCore.XMLElement("a:accent1", [], elements: [DrawingMLChartWriter.colorElement(palette.accent1)]),
                SwiftOfficeCore.XMLElement("a:accent2", [], elements: [DrawingMLChartWriter.colorElement(palette.accent2)]),
                SwiftOfficeCore.XMLElement("a:accent3", [], elements: [DrawingMLChartWriter.colorElement(palette.accent3)]),
                SwiftOfficeCore.XMLElement("a:accent4", [], elements: [DrawingMLChartWriter.colorElement(palette.accent4)]),
                SwiftOfficeCore.XMLElement("a:accent5", [], elements: [DrawingMLChartWriter.colorElement(palette.accent5)]),
                SwiftOfficeCore.XMLElement("a:accent6", [], elements: [DrawingMLChartWriter.colorElement(palette.accent6)]),
                SwiftOfficeCore.XMLElement("a:hlink", [], elements: [DrawingMLChartWriter.colorElement(palette.hyperlink)]),
                SwiftOfficeCore.XMLElement("a:folHlink", [], elements: [DrawingMLChartWriter.colorElement(palette.followedHyperlink)])
            ]
        )

        let fontScheme = SwiftOfficeCore.XMLElement(
            "a:fontScheme",
            [("name", themeName)],
            elements: [
                buildFontCollection(
                    tagName: "a:majorFont",
                    fontSet: theme.fonts.major,
                    fallbackLatin: "Aptos Display",
                    scriptOverrides: theme.fonts.majorScriptOverrides
                ),
                buildFontCollection(
                    tagName: "a:minorFont",
                    fontSet: theme.fonts.minor,
                    fallbackLatin: "Aptos",
                    scriptOverrides: theme.fonts.minorScriptOverrides
                )
            ]
        )

        let fmtScheme = buildFormatScheme(name: themeName)
        let themeElements = SwiftOfficeCore.XMLElement(
            "a:themeElements",
            [],
            elements: [clrScheme, fontScheme, fmtScheme]
        )

        let root = SwiftOfficeCore.XMLElement(
            "a:theme",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("name", theme.name.isEmpty ? "Office Theme" : theme.name)
            ],
            elements: [
                themeElements,
                SwiftOfficeCore.XMLElement("a:objectDefaults"),
                SwiftOfficeCore.XMLElement("a:extraClrSchemeLst")
            ]
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    private static func buildFontCollection(
        tagName: String,
        fontSet: FontSet,
        fallbackLatin: String,
        scriptOverrides: [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        let trimmedLatin = fontSet.latin?.trimmingCharacters(in: .whitespacesAndNewlines)
        let latinName = trimmedLatin.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackLatin
        let eaName = fontSet.eastAsian?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let csName = fontSet.complexScript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var elements: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:latin", [("typeface", latinName)]),
            SwiftOfficeCore.XMLElement("a:ea", [("typeface", eaName)]),
            SwiftOfficeCore.XMLElement("a:cs", [("typeface", csName)])
        ]
        for script in scriptOverrides.keys.sorted() {
            let trimmedScript = script.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedScript.isEmpty, let typeface = scriptOverrides[script] else { continue }
            elements.append(SwiftOfficeCore.XMLElement("a:font", [("script", trimmedScript), ("typeface", typeface)]))
        }
        return SwiftOfficeCore.XMLElement(tagName, [], elements: elements)
    }

    private static func phClr(_ transforms: [(String, Int)] = []) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(
            "a:schemeClr",
            [("val", "phClr")],
            elements: transforms.map { SwiftOfficeCore.XMLElement($0.0, [("val", String($0.1))]) }
        )
    }

    private static func buildFormatScheme(name: String) -> SwiftOfficeCore.XMLElement {
        func lineEntry(width: Int) -> SwiftOfficeCore.XMLElement {
            SwiftOfficeCore.XMLElement(
                "a:ln",
                [("w", String(width)), ("cap", "flat"), ("cmpd", "sng"), ("algn", "ctr")],
                elements: [
                    SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [phClr()]),
                    SwiftOfficeCore.XMLElement("a:prstDash", [("val", "solid")]),
                    SwiftOfficeCore.XMLElement("a:miter", [("lim", "800000")])
                ]
            )
        }

        let lnStyleLst = SwiftOfficeCore.XMLElement(
            "a:lnStyleLst",
            [],
            elements: [lineEntry(width: 6_350), lineEntry(width: 12_700), lineEntry(width: 19_050)]
        )

        let alphaBlack = SwiftOfficeCore.XMLElement(
            "a:srgbClr",
            [("val", "000000")],
            elements: [SwiftOfficeCore.XMLElement("a:alpha", [("val", "63000")])]
        )
        let shadowEffect = SwiftOfficeCore.XMLElement(
            "a:outerShdw",
            [("blurRad", "57150"), ("dist", "19050"), ("dir", "5400000"), ("algn", "ctr"), ("rotWithShape", "0")],
            elements: [alphaBlack]
        )
        let emptyEffect = SwiftOfficeCore.XMLElement("a:effectStyle", [], elements: [
            SwiftOfficeCore.XMLElement("a:effectLst")
        ])
        let thirdEffect = SwiftOfficeCore.XMLElement("a:effectStyle", [], elements: [
            SwiftOfficeCore.XMLElement("a:effectLst", [], elements: [shadowEffect])
        ])
        let effectStyleLst = SwiftOfficeCore.XMLElement(
            "a:effectStyleLst",
            [],
            elements: [emptyEffect, emptyEffect, thirdEffect]
        )

        return SwiftOfficeCore.XMLElement(
            "a:fmtScheme",
            [("name", name)],
            elements: [
                buildFormatSchemeFillStyleList(),
                lnStyleLst,
                effectStyleLst,
                buildFormatSchemeBackgroundFillStyleList()
            ]
        )
    }

    private static func buildFormatSchemeFillStyleList() -> SwiftOfficeCore.XMLElement {
        let fill1 = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [phClr()])
        let fill2 = SwiftOfficeCore.XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                SwiftOfficeCore.XMLElement("a:gsLst", [], elements: [
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "0")], elements: [
                        phClr([("a:lumMod", 110_000), ("a:satMod", 105_000), ("a:tint", 67_000)])
                    ]),
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "50000")], elements: [
                        phClr([("a:lumMod", 105_000), ("a:satMod", 103_000), ("a:tint", 73_000)])
                    ]),
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "100000")], elements: [
                        phClr([("a:lumMod", 105_000), ("a:satMod", 109_000), ("a:tint", 81_000)])
                    ])
                ]),
                SwiftOfficeCore.XMLElement("a:lin", [("ang", "5400000"), ("scaled", "0")])
            ]
        )
        let fill3 = SwiftOfficeCore.XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                SwiftOfficeCore.XMLElement("a:gsLst", [], elements: [
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "0")], elements: [
                        phClr([("a:satMod", 103_000), ("a:lumMod", 102_000), ("a:tint", 94_000)])
                    ]),
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "50000")], elements: [
                        phClr([("a:satMod", 110_000), ("a:lumMod", 100_000), ("a:shade", 100_000)])
                    ]),
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "100000")], elements: [
                        phClr([("a:lumMod", 99_000), ("a:satMod", 120_000), ("a:shade", 78_000)])
                    ])
                ]),
                SwiftOfficeCore.XMLElement("a:lin", [("ang", "5400000"), ("scaled", "0")])
            ]
        )
        return SwiftOfficeCore.XMLElement("a:fillStyleLst", [], elements: [fill1, fill2, fill3])
    }

    private static func buildFormatSchemeBackgroundFillStyleList() -> SwiftOfficeCore.XMLElement {
        let bg1 = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [phClr()])
        let bg2 = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
            phClr([("a:tint", 95_000), ("a:satMod", 170_000)])
        ])
        let bg3 = SwiftOfficeCore.XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                SwiftOfficeCore.XMLElement("a:gsLst", [], elements: [
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "0")], elements: [
                        phClr([("a:tint", 93_000), ("a:satMod", 150_000), ("a:shade", 98_000), ("a:lumMod", 102_000)])
                    ]),
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "50000")], elements: [
                        phClr([("a:tint", 98_000), ("a:satMod", 130_000), ("a:shade", 90_000), ("a:lumMod", 103_000)])
                    ]),
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "100000")], elements: [
                        phClr([("a:shade", 63_000), ("a:satMod", 120_000)])
                    ])
                ]),
                SwiftOfficeCore.XMLElement("a:lin", [("ang", "5400000"), ("scaled", "0")])
            ]
        )
        return SwiftOfficeCore.XMLElement("a:bgFillStyleLst", [], elements: [bg1, bg2, bg3])
    }
}
