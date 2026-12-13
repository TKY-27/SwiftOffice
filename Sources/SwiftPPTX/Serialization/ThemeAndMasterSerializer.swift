import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Shared DrawingML Primitives

enum DrawingMLXML {
    static func needsSpacePreserve(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if let first = text.first, first.isWhitespace { return true }
        if let last = text.last, last.isWhitespace { return true }
        return text.contains("  ") || text.contains("\t") || text.contains("\n") || text.contains("\r")
    }

    static func textElement(_ name: String, text: String) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = []
        if needsSpacePreserve(text) {
            attrs.append(("xml:space", "preserve"))
        }
        return SwiftOfficeCore.XMLElement(name, attrs, text: text)
    }

    static func color(_ slideColor: SlideColor) -> SwiftOfficeCore.XMLElement {
        switch slideColor {
        case .rgb(let r, let g, let b):
            return SwiftOfficeCore.XMLElement("a:srgbClr", [("val", String(format: "%02X%02X%02X", r, g, b))])
        case .scheme(let token):
            return SwiftOfficeCore.XMLElement("a:schemeClr", [("val", token.rawValue)])
        case .system(let name, let lastRGB):
            let cleaned = lastRGB.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "#", with: "")
                .uppercased()
            let validHex = (cleaned.count == 6 && UInt32(cleaned, radix: 16) != nil) ? cleaned : "000000"
            return SwiftOfficeCore.XMLElement("a:sysClr", [("val", name.isEmpty ? "windowText" : name), ("lastClr", validHex)])
        case .preset(let presetName):
            return SwiftOfficeCore.XMLElement("a:prstClr", [("val", presetName.isEmpty ? "black" : presetName)])
        case .modified(let base, let transforms):
            var element = color(base)
            for transform in transforms {
                element.append(
                    SwiftOfficeCore.XMLElement(transform.ooxmlTagName, [("val", String(transform.ooxmlThousandthsValue))])
                )
            }
            return element
        }
    }

    static func fill(_ fillStyle: FillStyle) -> SwiftOfficeCore.XMLElement {
        switch fillStyle {
        case .none, .picture:
            return SwiftOfficeCore.XMLElement("a:noFill")
        case .solid(let c):
            return SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [color(c)])
        case .linearGradient(let stops, let angleDegrees):
            return gradientFill(stops: stops, angleDegrees: angleDegrees)
        case .radialGradient(let stops, let centerX, let centerY):
            return radialGradientFill(stops: stops, centerX: centerX, centerY: centerY)
        }
    }

    static func radialGradientFill(stops: [GradientStop], centerX: Double, centerY: Double) -> SwiftOfficeCore.XMLElement {
        guard !stops.isEmpty else {
            return SwiftOfficeCore.XMLElement("a:noFill")
        }
        var effectiveStops = stops
        if effectiveStops.count == 1, let single = effectiveStops.first {
            effectiveStops.append(GradientStop(position: 1.0, color: single.color))
        }
        let gsElements = effectiveStops.map { stop -> SwiftOfficeCore.XMLElement in
            let pos = min(max(Int((stop.position * 100_000.0).rounded()), 0), 100_000)
            return SwiftOfficeCore.XMLElement("a:gs", [("pos", String(pos))], elements: [color(stop.color)])
        }
        let l = min(max(Int((centerX * 100_000.0).rounded()), 0), 100_000)
        let t = min(max(Int((centerY * 100_000.0).rounded()), 0), 100_000)
        let r = 100_000 - l
        let b = 100_000 - t
        return SwiftOfficeCore.XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                SwiftOfficeCore.XMLElement("a:gsLst", [], elements: gsElements),
                SwiftOfficeCore.XMLElement("a:path", [("path", "circle")], elements: [
                    SwiftOfficeCore.XMLElement("a:fillToRect", [
                        ("l", String(l)), ("t", String(t)), ("r", String(r)), ("b", String(b))
                    ])
                ])
            ]
        )
    }

    static func gradientFill(stops: [GradientStop], angleDegrees: Double) -> SwiftOfficeCore.XMLElement {
        guard !stops.isEmpty else {
            return SwiftOfficeCore.XMLElement("a:noFill")
        }
        var effectiveStops = stops
        if effectiveStops.count == 1, let single = effectiveStops.first {
            effectiveStops.append(GradientStop(position: 1.0, color: single.color))
        }
        let gsElements = effectiveStops.map { stop -> SwiftOfficeCore.XMLElement in
            let pos = min(max(Int((stop.position * 100_000.0).rounded()), 0), 100_000)
            return SwiftOfficeCore.XMLElement("a:gs", [("pos", String(pos))], elements: [color(stop.color)])
        }
        let angle = RotationAngle.degrees(angleDegrees).sixtiethsOfDegree
        return SwiftOfficeCore.XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                SwiftOfficeCore.XMLElement("a:gsLst", [], elements: gsElements),
                SwiftOfficeCore.XMLElement("a:lin", [("ang", String(angle)), ("scaled", "1")])
            ]
        )
    }

    static func line(_ stroke: StrokeStyle, tagName: String = "a:ln") -> SwiftOfficeCore.XMLElement {
        let widthEmu = max(0, stroke.width.emu)
        var children: [SwiftOfficeCore.XMLElement] = []
        if widthEmu == 0 {
            children.append(SwiftOfficeCore.XMLElement("a:noFill"))
        } else {
            children.append(SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [color(stroke.color)]))
        }
        if stroke.dash != .solid {
            children.append(SwiftOfficeCore.XMLElement("a:prstDash", [("val", stroke.dash.rawValue)]))
        }
        if stroke.headArrow != .none {
            children.append(SwiftOfficeCore.XMLElement("a:headEnd", [("type", stroke.headArrow.rawValue)]))
        }
        if stroke.tailArrow != .none {
            children.append(SwiftOfficeCore.XMLElement("a:tailEnd", [("type", stroke.tailArrow.rawValue)]))
        }
        return SwiftOfficeCore.XMLElement(tagName, [("w", String(widthEmu))], elements: children)
    }

    static func outerShadow(_ shadow: ShadowStyle) -> SwiftOfficeCore.XMLElement {
        let blur = max(0, shadow.blurRadius.emu)
        let dist = max(0, shadow.distance.emu)
        let dir = RotationAngle.degrees(shadow.angleDegrees).sixtiethsOfDegree
        let shadowColor = shadow.opacityPercent < 100
            ? shadow.color.withOpacity(shadow.opacityPercent)
            : shadow.color
        return SwiftOfficeCore.XMLElement(
            "a:outerShdw",
            [
                ("blurRad", String(blur)),
                ("dist", String(dist)),
                ("dir", String(dir)),
                ("algn", "tl"),
                ("rotWithShape", "0")
            ],
            elements: [color(shadowColor)]
        )
    }
}

// MARK: - Theme, Master, Layout, and Package Properties Serializer

enum ThemeAndMasterSerializer {
    private static let widescreenWidthEmu: Double = 12_192_000.0
    private static let widescreenHeightEmu: Double = 6_858_000.0
    private static let deterministicEpochISO = "1980-01-01T00:00:00Z"

    // MARK: Theme (ppt/theme/theme1.xml & theme2.xml)

    static func buildThemeDocument(_ theme: Theme) -> SwiftOfficeCore.XMLDocument {
        let palette = theme.palette
        let clrScheme = SwiftOfficeCore.XMLElement(
            "a:clrScheme",
            [("name", theme.name.isEmpty ? "Office" : theme.name)],
            elements: [
                SwiftOfficeCore.XMLElement("a:dk1", [], elements: [DrawingMLXML.color(palette.dark1)]),
                SwiftOfficeCore.XMLElement("a:lt1", [], elements: [DrawingMLXML.color(palette.light1)]),
                SwiftOfficeCore.XMLElement("a:dk2", [], elements: [DrawingMLXML.color(palette.dark2)]),
                SwiftOfficeCore.XMLElement("a:lt2", [], elements: [DrawingMLXML.color(palette.light2)]),
                SwiftOfficeCore.XMLElement("a:accent1", [], elements: [DrawingMLXML.color(palette.accent1)]),
                SwiftOfficeCore.XMLElement("a:accent2", [], elements: [DrawingMLXML.color(palette.accent2)]),
                SwiftOfficeCore.XMLElement("a:accent3", [], elements: [DrawingMLXML.color(palette.accent3)]),
                SwiftOfficeCore.XMLElement("a:accent4", [], elements: [DrawingMLXML.color(palette.accent4)]),
                SwiftOfficeCore.XMLElement("a:accent5", [], elements: [DrawingMLXML.color(palette.accent5)]),
                SwiftOfficeCore.XMLElement("a:accent6", [], elements: [DrawingMLXML.color(palette.accent6)]),
                SwiftOfficeCore.XMLElement("a:hlink", [], elements: [DrawingMLXML.color(palette.hyperlink)]),
                SwiftOfficeCore.XMLElement("a:folHlink", [], elements: [DrawingMLXML.color(palette.followedHyperlink)])
            ]
        )

        let fontScheme = SwiftOfficeCore.XMLElement(
            "a:fontScheme",
            [("name", theme.name.isEmpty ? "Office" : theme.name)],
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

        let fmtScheme = buildFormatScheme(name: theme.name.isEmpty ? "Office" : theme.name)
        let themeElements = SwiftOfficeCore.XMLElement("a:themeElements", [], elements: [clrScheme, fontScheme, fmtScheme])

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
        let latinName = (fontSet.latin?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackLatin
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
        let fill1 = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [phClr()])
        let fill2 = SwiftOfficeCore.XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                SwiftOfficeCore.XMLElement("a:gsLst", [], elements: [
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "0")], elements: [phClr([("a:lumMod", 110_000), ("a:satMod", 105_000), ("a:tint", 67_000)])]),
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
                    SwiftOfficeCore.XMLElement("a:gs", [("pos", "0")], elements: [phClr([("a:satMod", 103_000), ("a:lumMod", 102_000), ("a:tint", 94_000)])]),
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

        let shadowEffect = SwiftOfficeCore.XMLElement(
            "a:outerShdw",
            [("blurRad", "57150"), ("dist", "19050"), ("dir", "5400000"), ("algn", "ctr"), ("rotWithShape", "0")],
            elements: [
                SwiftOfficeCore.XMLElement("a:srgbClr", [("val", "000000")], elements: [SwiftOfficeCore.XMLElement("a:alpha", [("val", "63000")])])
            ]
        )
        let effectStyleLst = SwiftOfficeCore.XMLElement(
            "a:effectStyleLst",
            [],
            elements: [
                SwiftOfficeCore.XMLElement("a:effectStyle", [], elements: [SwiftOfficeCore.XMLElement("a:effectLst")]),
                SwiftOfficeCore.XMLElement("a:effectStyle", [], elements: [SwiftOfficeCore.XMLElement("a:effectLst")]),
                SwiftOfficeCore.XMLElement("a:effectStyle", [], elements: [SwiftOfficeCore.XMLElement("a:effectLst", [], elements: [shadowEffect])])
            ]
        )

        let bg1 = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [phClr()])
        let bg2 = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [phClr([("a:tint", 95_000), ("a:satMod", 170_000)])])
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

        return SwiftOfficeCore.XMLElement(
            "a:fmtScheme",
            [("name", name)],
            elements: [
                SwiftOfficeCore.XMLElement("a:fillStyleLst", [], elements: [fill1, fill2, fill3]),
                lnStyleLst,
                effectStyleLst,
                SwiftOfficeCore.XMLElement("a:bgFillStyleLst", [], elements: [bg1, bg2, bg3])
            ]
        )
    }

    // MARK: Slide Master (ppt/slideMasters/slideMaster1.xml)

    static func buildSlideMasterDocument(
        theme: Theme,
        slideSize: SlideSize,
        layoutRelIds: [String],
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLDocument {
        let sx = slideSize.width.emu > 0 ? Double(slideSize.width.emu) / widescreenWidthEmu : 1.0
        let sy = slideSize.height.emu > 0 ? Double(slideSize.height.emu) / widescreenHeightEmu : 1.0

        func scaledRect(x: Int64, y: Int64, cx: Int64, cy: Int64) -> (Int64, Int64, Int64, Int64) {
            (
                Int64((Double(x) * sx).rounded()),
                Int64((Double(y) * sy).rounded()),
                Int64((Double(cx) * sx).rounded()),
                Int64((Double(cy) * sy).rounded())
            )
        }

        let titleSp = buildPlaceholderShape(
            id: 2,
            name: "Title Placeholder 1",
            phAttributes: [("type", "title")],
            rect: scaledRect(x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563),
            bodyAnchor: "ctr",
            autofit: true,
            lstStyle: SwiftOfficeCore.XMLElement("a:lstStyle"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement("a:r", [], elements: [
                    SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage)]),
                    SwiftOfficeCore.XMLElement("a:t", text: "Click to edit Master title style")
                ]),
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let bodySp = buildPlaceholderShape(
            id: 3,
            name: "Text Placeholder 2",
            phAttributes: [("type", "body"), ("idx", "1")],
            rect: scaledRect(x: 838_200, y: 1_825_625, cx: 10_515_600, cy: 4_351_338),
            bodyAnchor: nil,
            autofit: true,
            lstStyle: SwiftOfficeCore.XMLElement("a:lstStyle"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement("a:pPr", [("lvl", "0")]),
                SwiftOfficeCore.XMLElement("a:r", [], elements: [
                    SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage)]),
                    SwiftOfficeCore.XMLElement("a:t", text: "Click to edit Master text styles")
                ]),
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let dtSp = buildPlaceholderShape(
            id: 4,
            name: "Date Placeholder 3",
            phAttributes: [("type", "dt"), ("idx", "2"), ("sz", "half")],
            rect: scaledRect(x: 838_200, y: 6_356_350, cx: 2_743_200, cy: 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "l"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement(
                    "a:fld",
                    [("id", "{16B19621-2A1D-4D73-B945-9E41AE23B587}"), ("type", "datetimeFigureOut")],
                    elements: [
                        SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                        SwiftOfficeCore.XMLElement("a:t", text: "1980-01-01")
                    ]
                ),
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let ftrSp = buildPlaceholderShape(
            id: 5,
            name: "Footer Placeholder 4",
            phAttributes: [("type", "ftr"), ("idx", "3"), ("sz", "quarter")],
            rect: scaledRect(x: 4_038_600, y: 6_356_350, cx: 4_114_800, cy: 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "ctr"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let sldNumSp = buildPlaceholderShape(
            id: 6,
            name: "Slide Number Placeholder 5",
            phAttributes: [("type", "sldNum"), ("idx", "4"), ("sz", "quarter")],
            rect: scaledRect(x: 8_610_600, y: 6_356_350, cx: 2_743_200, cy: 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "r"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement(
                    "a:fld",
                    [("id", "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}"), ("type", "slidenum")],
                    elements: [
                        SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                        SwiftOfficeCore.XMLElement("a:t", text: "‹#›")
                    ]
                ),
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let bg = SwiftOfficeCore.XMLElement("p:bg", [], elements: [
            SwiftOfficeCore.XMLElement("p:bgRef", [("idx", "1001")], elements: [
                SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "bg1")])
            ])
        ])

        let spTree = SwiftOfficeCore.XMLElement(
            "p:spTree",
            [],
            elements: [
                rootGroupNonVisualProps(),
                rootGroupShapeProps(),
                titleSp,
                bodySp,
                dtSp,
                ftrSp,
                sldNumSp
            ]
        )

        let cSld = SwiftOfficeCore.XMLElement("p:cSld", [], elements: [bg, spTree])
        let clrMap = buildColorMapElement(isDarkMaster: theme.usesDarkMasterBackground)

        let sldLayoutIdLst = SwiftOfficeCore.XMLElement(
            "p:sldLayoutIdLst",
            [],
            elements: layoutRelIds.enumerated().map { idx, relId in
                SwiftOfficeCore.XMLElement(
                    "p:sldLayoutId",
                    [("id", String(UInt64(2_147_483_649) + UInt64(idx))), ("r:id", relId)]
                )
            }
        )

        let txStyles = buildMasterTextStyles(defaultLanguage: defaultLanguage)

        let root = SwiftOfficeCore.XMLElement(
            "p:sldMaster",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: [cSld, clrMap, sldLayoutIdLst, txStyles]
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    // MARK: Slide Layouts (ppt/slideLayouts/slideLayout1..11.xml)

    static func buildSlideLayoutDocument(
        kind: SlideLayoutKind,
        slideSize: SlideSize,
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLDocument {
        let sx = slideSize.width.emu > 0 ? Double(slideSize.width.emu) / widescreenWidthEmu : 1.0
        let sy = slideSize.height.emu > 0 ? Double(slideSize.height.emu) / widescreenHeightEmu : 1.0

        func scaledRect(x: Int64, y: Int64, cx: Int64, cy: Int64) -> (Int64, Int64, Int64, Int64) {
            (
                Int64((Double(x) * sx).rounded()),
                Int64((Double(y) * sy).rounded()),
                Int64((Double(cx) * sx).rounded()),
                Int64((Double(cy) * sy).rounded())
            )
        }

        var shapes: [SwiftOfficeCore.XMLElement] = [rootGroupNonVisualProps(), rootGroupShapeProps()]
        var nextId = 2

        func addLayoutPlaceholder(
            name: String,
            ph: [(String, String)],
            x: Int64,
            y: Int64,
            cx: Int64,
            cy: Int64,
            vertical: Bool = false,
            anchor: String? = nil,
            listStyleChildren: [SwiftOfficeCore.XMLElement] = []
        ) {
            var bodyAttrs: [(String, String)] = []
            if vertical {
                bodyAttrs.append(("vert", "eaVert"))
            }
            if let anchor {
                bodyAttrs.append(("anchor", anchor))
            }
            let shape = SwiftOfficeCore.XMLElement(
                "p:sp",
                [],
                elements: [
                    SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [
                        SwiftOfficeCore.XMLElement("p:cNvPr", [("id", String(nextId)), ("name", name)]),
                        SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])]),
                        SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [SwiftOfficeCore.XMLElement("p:ph", ph)])
                    ]),
                    SwiftOfficeCore.XMLElement("p:spPr", [], elements: [
                        rectTransformElement(rect: scaledRect(x: x, y: y, cx: cx, cy: cy)),
                        SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", "rect")], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
                    ]),
                    SwiftOfficeCore.XMLElement("p:txBody", [], elements: [
                        SwiftOfficeCore.XMLElement("a:bodyPr", bodyAttrs),
                        SwiftOfficeCore.XMLElement("a:lstStyle", [], elements: listStyleChildren),
                        SwiftOfficeCore.XMLElement("a:p", [], elements: [
                            SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
                        ])
                    ])
                ]
            )
            shapes.append(shape)
            nextId += 1
        }

        switch kind {
        case .titleSlide:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "ctrTitle")],
                x: 1_524_000, y: 1_122_363, cx: 9_144_000, cy: 2_387_600,
                anchor: "b",
                listStyleChildren: [
                    SwiftOfficeCore.XMLElement("a:lvl1pPr", [("algn", "ctr")], elements: [
                        SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "5400")])
                    ])
                ]
            )
            addLayoutPlaceholder(
                name: "Subtitle 2",
                ph: [("type", "subTitle"), ("idx", "1")],
                x: 1_524_000, y: 3_602_038, cx: 9_144_000, cy: 1_655_762,
                listStyleChildren: [
                    SwiftOfficeCore.XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0"), ("algn", "ctr")], elements: [
                        SwiftOfficeCore.XMLElement("a:buNone"),
                        SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "2400")], elements: [
                            SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
                                SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                                    SwiftOfficeCore.XMLElement("a:tint", [("val", "75000")])
                                ])
                            ])
                        ])
                    ])
                ]
            )

        case .titleAndContent:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "title")],
                x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563
            )
            addLayoutPlaceholder(
                name: "Content Placeholder 2",
                ph: [("idx", "1")],
                x: 838_200, y: 1_825_625, cx: 10_515_600, cy: 4_351_338
            )

        case .sectionHeader:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "title")],
                x: 831_850, y: 1_709_738, cx: 10_515_600, cy: 2_852_737,
                anchor: "b"
            )
            addLayoutPlaceholder(
                name: "Text Placeholder 2",
                ph: [("type", "body"), ("idx", "1")],
                x: 831_850, y: 4_589_463, cx: 10_515_600, cy: 1_500_187,
                listStyleChildren: [
                    SwiftOfficeCore.XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0")], elements: [
                        SwiftOfficeCore.XMLElement("a:buNone"),
                        SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "2400")], elements: [
                            SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
                                SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                                    SwiftOfficeCore.XMLElement("a:tint", [("val", "75000")])
                                ])
                            ])
                        ])
                    ])
                ]
            )

        case .twoContent:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "title")],
                x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563
            )
            addLayoutPlaceholder(
                name: "Content Placeholder 2",
                ph: [("sz", "half"), ("idx", "1")],
                x: 838_200, y: 1_825_625, cx: 5_181_600, cy: 4_351_338
            )
            addLayoutPlaceholder(
                name: "Content Placeholder 3",
                ph: [("sz", "half"), ("idx", "2")],
                x: 6_172_200, y: 1_825_625, cx: 5_181_600, cy: 4_351_338
            )

        case .comparison:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "title")],
                x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563
            )
            addLayoutPlaceholder(
                name: "Text Placeholder 2",
                ph: [("type", "body"), ("sz", "half"), ("idx", "1")],
                x: 838_200, y: 1_825_625, cx: 5_181_600, cy: 782_638
            )
            addLayoutPlaceholder(
                name: "Content Placeholder 3",
                ph: [("sz", "half"), ("idx", "2")],
                x: 838_200, y: 2_608_263, cx: 5_181_600, cy: 3_568_700
            )
            addLayoutPlaceholder(
                name: "Text Placeholder 4",
                ph: [("type", "body"), ("sz", "half"), ("idx", "3")],
                x: 6_172_200, y: 1_825_625, cx: 5_181_600, cy: 782_638
            )
            addLayoutPlaceholder(
                name: "Content Placeholder 5",
                ph: [("sz", "half"), ("idx", "4")],
                x: 6_172_200, y: 2_608_263, cx: 5_181_600, cy: 3_568_700
            )

        case .titleOnly:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "title")],
                x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563
            )

        case .blank:
            break

        case .contentWithCaption:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "title")],
                x: 839_788, y: 457_200, cx: 3_932_237, cy: 1_600_200
            )
            addLayoutPlaceholder(
                name: "Content Placeholder 2",
                ph: [("sz", "half"), ("idx", "1")],
                x: 4_964_113, y: 457_200, cx: 6_389_687, cy: 5_719_763
            )
            addLayoutPlaceholder(
                name: "Text Placeholder 3",
                ph: [("type", "body"), ("sz", "half"), ("idx", "2")],
                x: 839_788, y: 2_190_750, cx: 3_932_237, cy: 3_986_213,
                listStyleChildren: [
                    SwiftOfficeCore.XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0")], elements: [
                        SwiftOfficeCore.XMLElement("a:buNone"),
                        SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "1600")])
                    ])
                ]
            )

        case .pictureWithCaption:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "title")],
                x: 839_788, y: 457_200, cx: 3_932_237, cy: 1_600_200
            )
            addLayoutPlaceholder(
                name: "Picture Placeholder 2",
                ph: [("type", "pic"), ("idx", "1")],
                x: 4_964_113, y: 457_200, cx: 6_389_687, cy: 5_719_763
            )
            addLayoutPlaceholder(
                name: "Text Placeholder 3",
                ph: [("type", "body"), ("sz", "quarter"), ("idx", "2")],
                x: 839_788, y: 2_190_750, cx: 3_932_237, cy: 3_986_213,
                listStyleChildren: [
                    SwiftOfficeCore.XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0")], elements: [
                        SwiftOfficeCore.XMLElement("a:buNone"),
                        SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "1600")])
                    ])
                ]
            )

        case .titleAndVerticalText:
            addLayoutPlaceholder(
                name: "Title 1",
                ph: [("type", "title")],
                x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563
            )
            addLayoutPlaceholder(
                name: "Vertical Text Placeholder 2",
                ph: [("type", "body"), ("orient", "vert"), ("idx", "1")],
                x: 838_200, y: 1_825_625, cx: 10_515_600, cy: 4_351_338,
                vertical: true
            )

        case .verticalTitleAndText:
            addLayoutPlaceholder(
                name: "Vertical Title 1",
                ph: [("type", "title"), ("orient", "vert")],
                x: 8_724_900, y: 365_125, cx: 2_628_900, cy: 5_811_838,
                vertical: true
            )
            addLayoutPlaceholder(
                name: "Vertical Text Placeholder 2",
                ph: [("type", "body"), ("orient", "vert"), ("sz", "half"), ("idx", "1")],
                x: 838_200, y: 365_125, cx: 7_734_300, cy: 5_811_838,
                vertical: true
            )
        }

        // Standard footer metadata placeholders on every layout
        addLayoutPlaceholder(
            name: "Date Placeholder \(nextId - 1)",
            ph: [("type", "dt"), ("idx", "10"), ("sz", "half")],
            x: 838_200, y: 6_356_350, cx: 2_743_200, cy: 365_125
        )
        addLayoutPlaceholder(
            name: "Footer Placeholder \(nextId - 1)",
            ph: [("type", "ftr"), ("idx", "11"), ("sz", "quarter")],
            x: 4_038_600, y: 6_356_350, cx: 4_114_800, cy: 365_125
        )
        addLayoutPlaceholder(
            name: "Slide Number Placeholder \(nextId - 1)",
            ph: [("type", "sldNum"), ("idx", "12"), ("sz", "quarter")],
            x: 8_610_600, y: 6_356_350, cx: 2_743_200, cy: 365_125
        )

        let cSld = SwiftOfficeCore.XMLElement(
            "p:cSld",
            [("name", kind.displayName)],
            elements: [SwiftOfficeCore.XMLElement("p:spTree", [], elements: shapes)]
        )
        let clrMapOvr = SwiftOfficeCore.XMLElement("p:clrMapOvr", [], elements: [SwiftOfficeCore.XMLElement("a:masterClrMapping")])

        let root = SwiftOfficeCore.XMLElement(
            "p:sldLayout",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML),
                ("type", kind.ooxmlType),
                ("preserve", "1")
            ],
            elements: [cSld, clrMapOvr]
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    // MARK: Notes Master (ppt/notesMasters/notesMaster1.xml)

    static func buildNotesMasterDocument(defaultLanguage: String) -> SwiftOfficeCore.XMLDocument {
        let hdrSp = buildPlaceholderShape(
            id: 2,
            name: "Header Placeholder 1",
            phAttributes: [("type", "hdr"), ("sz", "quarter")],
            rect: (685_800, 457_200, 2_971_800, 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "l"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])])
        )

        let dtSp = buildPlaceholderShape(
            id: 3,
            name: "Date Placeholder 2",
            phAttributes: [("type", "dt"), ("idx", "1"), ("sz", "quarter")],
            rect: (3_886_200, 457_200, 2_286_000, 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "r"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement(
                    "a:fld",
                    [("id", "{16B19621-2A1D-4D73-B945-9E41AE23B587}"), ("type", "datetimeFigureOut")],
                    elements: [
                        SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                        SwiftOfficeCore.XMLElement("a:t", text: "1980-01-01")
                    ]
                ),
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let sldImgSp = SwiftOfficeCore.XMLElement(
            "p:sp",
            [],
            elements: [
                SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [
                    SwiftOfficeCore.XMLElement("p:cNvPr", [("id", "4"), ("name", "Slide Image Placeholder 3")]),
                    SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [
                        SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1"), ("noRot", "1"), ("noChangeAspect", "1")])
                    ]),
                    SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [
                        SwiftOfficeCore.XMLElement("p:ph", [("type", "sldImg"), ("idx", "2")])
                    ])
                ]),
                SwiftOfficeCore.XMLElement("p:spPr", [], elements: [
                    rectTransformElement(rect: (1_143_000, 1_085_850, 4_572_000, 2_571_750)),
                    SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", "rect")], elements: [SwiftOfficeCore.XMLElement("a:avLst")]),
                    SwiftOfficeCore.XMLElement("a:noFill"),
                    SwiftOfficeCore.XMLElement("a:ln", [("w", "12700")], elements: [
                        SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [SwiftOfficeCore.XMLElement("a:prstClr", [("val", "black")])])
                    ])
                ])
            ]
        )

        let bodySp = buildPlaceholderShape(
            id: 5,
            name: "Notes Placeholder 4",
            phAttributes: [("type", "body"), ("idx", "3"), ("sz", "quarter")],
            rect: (685_800, 4_000_500, 5_486_400, 4_114_800),
            bodyAnchor: nil,
            autofit: false,
            lstStyle: SwiftOfficeCore.XMLElement("a:lstStyle"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement("a:pPr", [("lvl", "0")]),
                SwiftOfficeCore.XMLElement("a:r", [], elements: [
                    SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage)]),
                    SwiftOfficeCore.XMLElement("a:t", text: "Click to edit Master notes style")
                ]),
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let ftrSp = buildPlaceholderShape(
            id: 6,
            name: "Footer Placeholder 5",
            phAttributes: [("type", "ftr"), ("idx", "4"), ("sz", "quarter")],
            rect: (685_800, 8_321_038, 2_971_800, 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "l"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])])
        )

        let sldNumSp = buildPlaceholderShape(
            id: 7,
            name: "Slide Number Placeholder 6",
            phAttributes: [("type", "sldNum"), ("idx", "5"), ("sz", "quarter")],
            rect: (3_886_200, 8_321_038, 2_286_000, 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "r"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement(
                    "a:fld",
                    [("id", "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}"), ("type", "slidenum")],
                    elements: [
                        SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                        SwiftOfficeCore.XMLElement("a:t", text: "‹#›")
                    ]
                ),
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let bg = SwiftOfficeCore.XMLElement("p:bg", [], elements: [
            SwiftOfficeCore.XMLElement("p:bgRef", [("idx", "1001")], elements: [
                SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "bg1")])
            ])
        ])

        let spTree = SwiftOfficeCore.XMLElement(
            "p:spTree",
            [],
            elements: [
                rootGroupNonVisualProps(),
                rootGroupShapeProps(),
                hdrSp,
                dtSp,
                sldImgSp,
                bodySp,
                ftrSp,
                sldNumSp
            ]
        )

        let cSld = SwiftOfficeCore.XMLElement("p:cSld", [], elements: [bg, spTree])
        let clrMap = buildColorMapElement(isDarkMaster: false)
        let notesStyle = buildTextListStyle(tagName: "p:notesStyle", defaultLanguage: defaultLanguage, baseSizeHundredths: 1200)

        let root = SwiftOfficeCore.XMLElement(
            "p:notesMaster",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: [cSld, clrMap, notesStyle]
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    // MARK: Presentation Default Text Style & Package Property Parts

    static func buildDefaultTextStyle(defaultLanguage: String) -> SwiftOfficeCore.XMLElement {
        buildTextListStyle(tagName: "p:defaultTextStyle", defaultLanguage: defaultLanguage, baseSizeHundredths: 1800)
    }

    static func buildPresentationPropertiesDocument() -> SwiftOfficeCore.XMLDocument {
        SwiftOfficeCore.XMLDocument(
            root: SwiftOfficeCore.XMLElement(
                "p:presentationPr",
                [
                    ("xmlns:a", OPCNamespaces.drawingML),
                    ("xmlns:r", OPCNamespaces.relationships),
                    ("xmlns:p", OPCNamespaces.presentationML)
                ]
            )
        )
    }

    static func buildViewPropertiesDocument() -> SwiftOfficeCore.XMLDocument {
        let scale = SwiftOfficeCore.XMLElement("p:scale", [], elements: [
            SwiftOfficeCore.XMLElement("a:sx", [("n", "100"), ("d", "100")]),
            SwiftOfficeCore.XMLElement("a:sy", [("n", "100"), ("d", "100")])
        ])
        let cViewPrScale = SwiftOfficeCore.XMLElement("p:cViewPr", [("varScale", "1")], elements: [
            scale,
            SwiftOfficeCore.XMLElement("p:origin", [("x", "0"), ("y", "0")])
        ])
        let notesViewPr = SwiftOfficeCore.XMLElement("p:cViewPr", [], elements: [
            scale,
            SwiftOfficeCore.XMLElement("p:origin", [("x", "0"), ("y", "0")])
        ])

        let root = SwiftOfficeCore.XMLElement(
            "p:viewPr",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: [
                SwiftOfficeCore.XMLElement("p:normalViewPr", [], elements: [
                    SwiftOfficeCore.XMLElement("p:restoredLeft", [("sz", "15620")]),
                    SwiftOfficeCore.XMLElement("p:restoredTop", [("sz", "94660")])
                ]),
                SwiftOfficeCore.XMLElement("p:slideViewPr", [], elements: [
                    SwiftOfficeCore.XMLElement("p:cSldViewPr", [], elements: [
                        cViewPrScale,
                        SwiftOfficeCore.XMLElement("p:guideLst")
                    ])
                ]),
                SwiftOfficeCore.XMLElement("p:notesTextViewPr", [], elements: [notesViewPr]),
                SwiftOfficeCore.XMLElement("p:gridSpacing", [("cx", "72008"), ("cy", "72008")])
            ]
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    static func buildTableStylesDocument() -> SwiftOfficeCore.XMLDocument {
        SwiftOfficeCore.XMLDocument(
            root: SwiftOfficeCore.XMLElement(
                "a:tblStyleLst",
                [
                    ("xmlns:a", OPCNamespaces.drawingML),
                    ("def", SlideTable.defaultStyleGUID)
                ]
            )
        )
    }

    static func buildCorePropertiesDocument(
        properties: DocumentProperties,
        generatorName: String,
        deterministicTimestamps: Bool
    ) -> SwiftOfficeCore.XMLDocument {
        let fallbackAuthor = properties.author ?? generatorName
        let modifiedBy = properties.lastModifiedBy ?? properties.author ?? generatorName

        let createdString: String
        if let created = properties.created {
            createdString = formatISO8601UTC(created)
        } else if deterministicTimestamps {
            createdString = deterministicEpochISO
        } else {
            createdString = formatISO8601UTC(Date())
        }

        let modifiedString: String
        if let modified = properties.modified {
            modifiedString = formatISO8601UTC(modified)
        } else if deterministicTimestamps {
            modifiedString = properties.created.map(formatISO8601UTC) ?? deterministicEpochISO
        } else {
            modifiedString = formatISO8601UTC(Date())
        }

        var children: [SwiftOfficeCore.XMLElement] = []
        if let title = properties.title {
            children.append(DrawingMLXML.textElement("dc:title", text: title))
        }
        if let subject = properties.subject {
            children.append(DrawingMLXML.textElement("dc:subject", text: subject))
        }
        children.append(DrawingMLXML.textElement("dc:creator", text: fallbackAuthor))
        if !properties.keywords.isEmpty {
            children.append(DrawingMLXML.textElement("cp:keywords", text: properties.keywords.joined(separator: ", ")))
        }
        if let description = properties.description {
            children.append(DrawingMLXML.textElement("dc:description", text: description))
        }
        children.append(DrawingMLXML.textElement("cp:lastModifiedBy", text: modifiedBy))
        children.append(SwiftOfficeCore.XMLElement("cp:revision", text: "1"))
        children.append(SwiftOfficeCore.XMLElement("dcterms:created", [("xsi:type", "dcterms:W3CDTF")], text: createdString))
        children.append(SwiftOfficeCore.XMLElement("dcterms:modified", [("xsi:type", "dcterms:W3CDTF")], text: modifiedString))
        if let category = properties.category {
            children.append(DrawingMLXML.textElement("cp:category", text: category))
        }

        let root = SwiftOfficeCore.XMLElement(
            "cp:coreProperties",
            [
                ("xmlns:cp", "http://schemas.openxmlformats.org/package/2006/metadata/core-properties"),
                ("xmlns:dc", "http://purl.org/dc/elements/1.1/"),
                ("xmlns:dcterms", "http://purl.org/dc/terms/"),
                ("xmlns:dcmitype", "http://purl.org/dc/dcmitype/"),
                ("xmlns:xsi", "http://www.w3.org/2001/XMLSchema-instance")
            ],
            elements: children
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    static func buildExtendedPropertiesDocument(
        presentation: Presentation,
        generatorName: String
    ) -> SwiftOfficeCore.XMLDocument {
        var wordCount = 0
        var paragraphCount = 0
        var notesCount = 0
        var hiddenCount = 0

        func accumulate(textBody: TextBody) {
            for paragraph in textBody.paragraphs {
                let text = paragraph.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    paragraphCount += 1
                    wordCount += text.split(whereSeparator: \.isWhitespace).count
                }
            }
        }

        func accumulate(plainText: String) {
            let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            paragraphCount += 1
            wordCount += trimmed.split(whereSeparator: \.isWhitespace).count
        }

        func accumulate(elements: [SlideElement], depth: Int = 0) {
            guard depth <= 256 else { return }
            for el in elements {
                switch el {
                case .textBox(let tb):
                    accumulate(textBody: tb.text)
                case .shape(let sh):
                    if let body = sh.text { accumulate(textBody: body) }
                case .table(let tbl):
                    for row in tbl.table.rows {
                        for cell in row.cells {
                            accumulate(textBody: cell.text)
                        }
                    }
                case .group(let grp):
                    accumulate(elements: grp.elements, depth: depth + 1)
                case .picture, .chart, .connector, .preserved:
                    break
                }
            }
        }

        for slide in presentation.slides {
            if slide.isHidden { hiddenCount += 1 }
            if let title = slide.title { accumulate(plainText: title) }
            if let subtitle = slide.subtitle { accumulate(plainText: subtitle) }
            accumulate(elements: slide.elements)
            if let notes = slide.notes {
                notesCount += 1
                accumulate(textBody: notes.body)
            }
        }

        let formatName: String
        if presentation.slideSize == .widescreen16x9 {
            formatName = "Widescreen"
        } else if presentation.slideSize == .standard4x3 {
            formatName = "On-screen Show (4:3)"
        } else {
            formatName = "Custom"
        }

        let appName = generatorName.isEmpty ? "SwiftOffice" : generatorName
        var children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("TotalTime", text: "0"),
            SwiftOfficeCore.XMLElement("Words", text: String(wordCount)),
            DrawingMLXML.textElement("Application", text: appName),
            SwiftOfficeCore.XMLElement("PresentationFormat", text: formatName),
            SwiftOfficeCore.XMLElement("Paragraphs", text: String(paragraphCount)),
            SwiftOfficeCore.XMLElement("Slides", text: String(presentation.slides.count)),
            SwiftOfficeCore.XMLElement("Notes", text: String(notesCount)),
            SwiftOfficeCore.XMLElement("HiddenSlides", text: String(hiddenCount)),
            SwiftOfficeCore.XMLElement("MMClips", text: "0"),
            SwiftOfficeCore.XMLElement("ScaleCrop", text: "false")
        ]
        if let company = presentation.properties.company {
            children.append(DrawingMLXML.textElement("Company", text: company))
        }
        children.append(contentsOf: [
            SwiftOfficeCore.XMLElement("LinksUpToDate", text: "false"),
            SwiftOfficeCore.XMLElement("SharedDoc", text: "false"),
            SwiftOfficeCore.XMLElement("HyperlinksChanged", text: "false"),
            SwiftOfficeCore.XMLElement("AppVersion", text: "16.0000")
        ])

        let root = SwiftOfficeCore.XMLElement(
            "Properties",
            [
                ("xmlns", "http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"),
                ("xmlns:vt", "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes")
            ],
            elements: children
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    // MARK: Private Shared Helpers

    static func rootGroupNonVisualProps() -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("p:nvGrpSpPr", [], elements: [
            SwiftOfficeCore.XMLElement("p:cNvPr", [("id", "1"), ("name", "")]),
            SwiftOfficeCore.XMLElement("p:cNvGrpSpPr"),
            SwiftOfficeCore.XMLElement("p:nvPr")
        ])
    }

    static func rootGroupShapeProps() -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("p:grpSpPr", [], elements: [
            SwiftOfficeCore.XMLElement("a:xfrm", [], elements: [
                SwiftOfficeCore.XMLElement("a:off", [("x", "0"), ("y", "0")]),
                SwiftOfficeCore.XMLElement("a:ext", [("cx", "0"), ("cy", "0")]),
                SwiftOfficeCore.XMLElement("a:chOff", [("x", "0"), ("y", "0")]),
                SwiftOfficeCore.XMLElement("a:chExt", [("cx", "0"), ("cy", "0")])
            ])
        ])
    }

    private static func rectTransformElement(rect: (Int64, Int64, Int64, Int64)) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("a:xfrm", [], elements: [
            SwiftOfficeCore.XMLElement("a:off", [("x", String(rect.0)), ("y", String(rect.1))]),
            SwiftOfficeCore.XMLElement("a:ext", [("cx", String(max(0, rect.2))), ("cy", String(max(0, rect.3)))])
        ])
    }

    private static func buildPlaceholderShape(
        id: Int,
        name: String,
        phAttributes: [(String, String)],
        rect: (Int64, Int64, Int64, Int64),
        bodyAnchor: String?,
        autofit: Bool,
        lstStyle: SwiftOfficeCore.XMLElement,
        paragraph: SwiftOfficeCore.XMLElement
    ) -> SwiftOfficeCore.XMLElement {
        var bodyAttrs: [(String, String)] = [
            ("vert", "horz"),
            ("lIns", "91440"),
            ("tIns", "45720"),
            ("rIns", "91440"),
            ("bIns", "45720"),
            ("rtlCol", "0")
        ]
        if let bodyAnchor {
            bodyAttrs.append(("anchor", bodyAnchor))
        }
        let bodyChildren: [SwiftOfficeCore.XMLElement] = autofit ? [SwiftOfficeCore.XMLElement("a:normAutofit")] : []

        return SwiftOfficeCore.XMLElement(
            "p:sp",
            [],
            elements: [
                SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [
                    SwiftOfficeCore.XMLElement("p:cNvPr", [("id", String(id)), ("name", name)]),
                    SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])]),
                    SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [SwiftOfficeCore.XMLElement("p:ph", phAttributes)])
                ]),
                SwiftOfficeCore.XMLElement("p:spPr", [], elements: [
                    rectTransformElement(rect: rect),
                    SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", "rect")], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
                ]),
                SwiftOfficeCore.XMLElement("p:txBody", [], elements: [
                    SwiftOfficeCore.XMLElement("a:bodyPr", bodyAttrs, elements: bodyChildren),
                    lstStyle,
                    paragraph
                ])
            ]
        )
    }

    private static func buildFooterMetaListStyle(alignment: String) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("a:lstStyle", [], elements: [
            SwiftOfficeCore.XMLElement("a:lvl1pPr", [("algn", alignment)], elements: [
                SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "1200")], elements: [
                    SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
                        SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                            SwiftOfficeCore.XMLElement("a:tint", [("val", "75000")])
                        ])
                    ])
                ])
            ])
        ])
    }

    private static func buildColorMapElement(isDarkMaster: Bool) -> SwiftOfficeCore.XMLElement {
        let attrs: [(String, String)] = [
            ("bg1", isDarkMaster ? "dk1" : "lt1"),
            ("tx1", isDarkMaster ? "lt1" : "dk1"),
            ("bg2", isDarkMaster ? "dk2" : "lt2"),
            ("tx2", isDarkMaster ? "lt2" : "dk2"),
            ("accent1", "accent1"),
            ("accent2", "accent2"),
            ("accent3", "accent3"),
            ("accent4", "accent4"),
            ("accent5", "accent5"),
            ("accent6", "accent6"),
            ("hlink", "hlink"),
            ("folHlink", "folHlink")
        ]
        return SwiftOfficeCore.XMLElement("p:clrMap", attrs)
    }

    private static func buildMasterTextStyles(defaultLanguage: String) -> SwiftOfficeCore.XMLElement {
        let titleStyle = SwiftOfficeCore.XMLElement("p:titleStyle", [], elements: [
            SwiftOfficeCore.XMLElement(
                "a:lvl1pPr",
                [
                    ("algn", "l"),
                    ("defTabSz", "914400"),
                    ("rtl", "0"),
                    ("eaLnBrk", "1"),
                    ("latinLnBrk", "0"),
                    ("hangingPunct", "1")
                ],
                elements: [
                    SwiftOfficeCore.XMLElement("a:spcBef", [], elements: [SwiftOfficeCore.XMLElement("a:spcPct", [("val", "0")])]),
                    SwiftOfficeCore.XMLElement("a:buNone"),
                    SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "3800"), ("kern", "1200")], elements: [
                        SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")])]),
                        SwiftOfficeCore.XMLElement("a:latin", [("typeface", "+mj-lt")]),
                        SwiftOfficeCore.XMLElement("a:ea", [("typeface", "+mj-ea")]),
                        SwiftOfficeCore.XMLElement("a:cs", [("typeface", "+mj-cs")])
                    ])
                ]
            )
        ])

        let bodySizes = [2800, 2400, 2000, 1800, 1800, 1800, 1800, 1800, 1800]
        let bodySpacings = [1000, 800, 600, 400, 400, 400, 400, 400, 400]
        var bodyLevels: [SwiftOfficeCore.XMLElement] = []
        for idx in 0..<9 {
            let marL = 228_600 + idx * 457_200
            bodyLevels.append(
                SwiftOfficeCore.XMLElement(
                    "a:lvl\(idx + 1)pPr",
                    [
                        ("marL", String(marL)),
                        ("indent", "-228600"),
                        ("algn", "l"),
                        ("defTabSz", "914400"),
                        ("rtl", "0"),
                        ("eaLnBrk", "1"),
                        ("latinLnBrk", "0"),
                        ("hangingPunct", "1")
                    ],
                    elements: [
                        SwiftOfficeCore.XMLElement("a:spcBef", [], elements: [SwiftOfficeCore.XMLElement("a:spcPts", [("val", String(bodySpacings[idx]))])]),
                        SwiftOfficeCore.XMLElement("a:buFont", [
                            ("typeface", "Arial"), ("panose", "020B0604020202020204"), ("pitchFamily", "34"), ("charset", "0")
                        ]),
                        SwiftOfficeCore.XMLElement("a:buChar", [("char", "•")]),
                        SwiftOfficeCore.XMLElement("a:defRPr", [("sz", String(bodySizes[idx])), ("kern", "1200")], elements: [
                            SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")])]),
                            SwiftOfficeCore.XMLElement("a:latin", [("typeface", "+mn-lt")]),
                            SwiftOfficeCore.XMLElement("a:ea", [("typeface", "+mn-ea")]),
                            SwiftOfficeCore.XMLElement("a:cs", [("typeface", "+mn-cs")])
                        ])
                    ]
                )
            )
        }
        let bodyStyle = SwiftOfficeCore.XMLElement("p:bodyStyle", [], elements: bodyLevels)
        let otherStyle = buildTextListStyle(tagName: "p:otherStyle", defaultLanguage: defaultLanguage, baseSizeHundredths: 1800)

        return SwiftOfficeCore.XMLElement("p:txStyles", [], elements: [titleStyle, bodyStyle, otherStyle])
    }

    private static func buildTextListStyle(
        tagName: String,
        defaultLanguage: String,
        baseSizeHundredths: Int
    ) -> SwiftOfficeCore.XMLElement {
        var children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:defPPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:defRPr", [("lang", defaultLanguage)])
            ])
        ]
        for idx in 0..<9 {
            let marL = idx * 457_200
            children.append(
                SwiftOfficeCore.XMLElement(
                    "a:lvl\(idx + 1)pPr",
                    [
                        ("marL", String(marL)),
                        ("algn", "l"),
                        ("defTabSz", "914400"),
                        ("rtl", "0"),
                        ("eaLnBrk", "1"),
                        ("latinLnBrk", "0"),
                        ("hangingPunct", "1")
                    ],
                    elements: [
                        SwiftOfficeCore.XMLElement("a:defRPr", [("sz", String(baseSizeHundredths)), ("kern", "1200")], elements: [
                            SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")])]),
                            SwiftOfficeCore.XMLElement("a:latin", [("typeface", "+mn-lt")]),
                            SwiftOfficeCore.XMLElement("a:ea", [("typeface", "+mn-ea")]),
                            SwiftOfficeCore.XMLElement("a:cs", [("typeface", "+mn-cs")])
                        ])
                    ]
                )
            )
        }
        return SwiftOfficeCore.XMLElement(tagName, [], elements: children)
    }

    private static func formatISO8601UTC(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
