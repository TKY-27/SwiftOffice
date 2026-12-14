import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Shared DrawingML Primitives

enum DrawingMLXML {
    static func needsSpacePreserve(_ text: String) -> Bool {
        DrawingMLChartWriter.needsSpacePreserve(text)
    }

    static func textElement(_ name: String, text: String) -> SwiftOfficeCore.XMLElement {
        DrawingMLChartWriter.textElement(name, text: text)
    }

    static func color(_ slideColor: SlideColor) -> SwiftOfficeCore.XMLElement {
        DrawingMLChartWriter.colorElement(slideColor)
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

    static func radialGradientFill(
        stops: [GradientStop],
        centerX: Double,
        centerY: Double
    ) -> SwiftOfficeCore.XMLElement {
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

// MARK: - Theme, Notes Master, and Package Properties Serializer

enum ThemeAndMasterSerializer {
    static let widescreenWidthEmu: Double = 12_192_000.0
    static let widescreenHeightEmu: Double = 6_858_000.0

    // MARK: Theme (ppt/theme/theme1.xml & theme2.xml)

    static func buildThemeDocument(_ theme: Theme) -> SwiftOfficeCore.XMLDocument {
        let palette = theme.palette
        let themeName = theme.name.isEmpty ? "Office" : theme.name
        let clrScheme = SwiftOfficeCore.XMLElement(
            "a:clrScheme",
            [("name", themeName)],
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

// MARK: - Notes Master & Package Property Parts

extension ThemeAndMasterSerializer {
    static func buildNotesMasterDocument(defaultLanguage: String) -> SwiftOfficeCore.XMLDocument {
        let (hdrSp, dtSp) = buildNotesMasterHeaderShapes(defaultLanguage: defaultLanguage)
        let sldImgSp = buildNotesMasterSlideImageShape()
        let (bodySp, ftrSp, sldNumSp) = buildNotesMasterBodyAndFooterShapes(defaultLanguage: defaultLanguage)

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
        let notesStyle = buildTextListStyle(
            tagName: "p:notesStyle",
            defaultLanguage: defaultLanguage,
            baseSizeHundredths: 1200
        )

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

    private static func buildNotesMasterHeaderShapes(
        defaultLanguage: String
    ) -> (SwiftOfficeCore.XMLElement, SwiftOfficeCore.XMLElement) {
        let endPara = SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
        let hdrSp = buildPlaceholderShape(
            id: 2,
            name: "Header Placeholder 1",
            phAttributes: [("type", "hdr"), ("sz", "quarter")],
            rect: (685_800, 457_200, 2_971_800, 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "l"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [endPara])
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
                endPara
            ])
        )
        return (hdrSp, dtSp)
    }

    private static func buildNotesMasterSlideImageShape() -> SwiftOfficeCore.XMLElement {
        let blackStroke = SwiftOfficeCore.XMLElement("a:ln", [("w", "12700")], elements: [
            SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
                SwiftOfficeCore.XMLElement("a:prstClr", [("val", "black")])
            ])
        ])
        let rectGeom = SwiftOfficeCore.XMLElement(
            "a:prstGeom",
            [("prst", "rect")],
            elements: [SwiftOfficeCore.XMLElement("a:avLst")]
        )
        return SwiftOfficeCore.XMLElement(
            "p:sp",
            [],
            elements: [
                SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [
                    SwiftOfficeCore.XMLElement("p:cNvPr", [("id", "4"), ("name", "Slide Image Placeholder 3")]),
                    SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [
                        SwiftOfficeCore.XMLElement(
                            "a:spLocks",
                            [("noGrp", "1"), ("noRot", "1"), ("noChangeAspect", "1")]
                        )
                    ]),
                    SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [
                        SwiftOfficeCore.XMLElement("p:ph", [("type", "sldImg"), ("idx", "2")])
                    ])
                ]),
                SwiftOfficeCore.XMLElement("p:spPr", [], elements: [
                    rectTransformElement(rect: (1_143_000, 1_085_850, 4_572_000, 2_571_750)),
                    rectGeom,
                    SwiftOfficeCore.XMLElement("a:noFill"),
                    blackStroke
                ])
            ]
        )
    }

    private static func buildNotesMasterBodyAndFooterShapes(
        defaultLanguage: String
    ) -> (SwiftOfficeCore.XMLElement, SwiftOfficeCore.XMLElement, SwiftOfficeCore.XMLElement) {
        let endPara = SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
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
                endPara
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
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [endPara])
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
                endPara
            ])
        )
        return (bodySp, ftrSp, sldNumSp)
    }

    static func buildDefaultTextStyle(defaultLanguage: String) -> SwiftOfficeCore.XMLElement {
        buildTextListStyle(
            tagName: "p:defaultTextStyle",
            defaultLanguage: defaultLanguage,
            baseSizeHundredths: 1800
        )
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

    private struct PresentationTextStats {
        var wordCount = 0
        var paragraphCount = 0
        var notesCount = 0
        var hiddenCount = 0

        mutating func accumulate(textBody: TextBody) {
            for paragraph in textBody.paragraphs {
                accumulate(plainText: paragraph.plainText)
            }
        }

        mutating func accumulate(plainText: String) {
            let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            paragraphCount += 1
            wordCount += trimmed.split(whereSeparator: \.isWhitespace).count
        }

        mutating func accumulate(elements: [SlideElement], depth: Int = 0) {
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
    }

    static func buildExtendedPropertiesDocument(
        presentation: Presentation,
        generatorName: String
    ) -> SwiftOfficeCore.XMLDocument {
        var stats = PresentationTextStats()
        for slide in presentation.slides {
            if slide.isHidden { stats.hiddenCount += 1 }
            if let title = slide.title { stats.accumulate(plainText: title) }
            if let subtitle = slide.subtitle { stats.accumulate(plainText: subtitle) }
            stats.accumulate(elements: slide.elements)
            if let notes = slide.notes {
                stats.notesCount += 1
                stats.accumulate(textBody: notes.body)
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

        let trimmedApp = presentation.properties.application?.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = (trimmedApp?.isEmpty == false)
            ? (trimmedApp ?? "SwiftOffice")
            : (generatorName.isEmpty ? "SwiftOffice" : generatorName)
        let totalTime = max(0, presentation.properties.totalEditingMinutes ?? 0)
        let trimmedVer = presentation.properties.appVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let appVersion = (trimmedVer?.isEmpty == false) ? (trimmedVer ?? "16.0000") : "16.0000"

        var children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("TotalTime", text: String(totalTime)),
            SwiftOfficeCore.XMLElement("Words", text: String(stats.wordCount)),
            DrawingMLXML.textElement("Application", text: appName),
            SwiftOfficeCore.XMLElement("PresentationFormat", text: formatName),
            SwiftOfficeCore.XMLElement("Paragraphs", text: String(stats.paragraphCount)),
            SwiftOfficeCore.XMLElement("Slides", text: String(presentation.slides.count)),
            SwiftOfficeCore.XMLElement("Notes", text: String(stats.notesCount)),
            SwiftOfficeCore.XMLElement("HiddenSlides", text: String(stats.hiddenCount)),
            SwiftOfficeCore.XMLElement("MMClips", text: "0"),
            SwiftOfficeCore.XMLElement("ScaleCrop", text: "false")
        ]
        if let manager = presentation.properties.manager {
            children.append(DrawingMLXML.textElement("Manager", text: manager))
        }
        if let company = presentation.properties.company {
            children.append(DrawingMLXML.textElement("Company", text: company))
        }
        children.append(contentsOf: [
            SwiftOfficeCore.XMLElement("LinksUpToDate", text: "false"),
            SwiftOfficeCore.XMLElement("SharedDoc", text: "false"),
            SwiftOfficeCore.XMLElement("HyperlinksChanged", text: "false"),
            SwiftOfficeCore.XMLElement("AppVersion", text: appVersion)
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
}
