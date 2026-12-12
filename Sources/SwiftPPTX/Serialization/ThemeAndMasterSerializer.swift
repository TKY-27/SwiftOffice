import struct SwiftOfficeCore.XMLDocument
import struct SwiftOfficeCore.XMLElement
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

    static func textElement(_ name: String, text: String) -> XMLElement {
        var attrs: [(String, String)] = []
        if needsSpacePreserve(text) {
            attrs.append(("xml:space", "preserve"))
        }
        return XMLElement(name, attrs, text: text)
    }

    static func color(_ slideColor: SlideColor) -> XMLElement {
        switch slideColor {
        case .rgb(let r, let g, let b):
            return XMLElement("a:srgbClr", [("val", String(format: "%02X%02X%02X", r, g, b))])
        case .scheme(let token):
            return XMLElement("a:schemeClr", [("val", token.rawValue)])
        case .system(let name, let lastRGB):
            let cleaned = lastRGB.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "#", with: "")
                .uppercased()
            let validHex = (cleaned.count == 6 && UInt32(cleaned, radix: 16) != nil) ? cleaned : "000000"
            return XMLElement("a:sysClr", [("val", name.isEmpty ? "windowText" : name), ("lastClr", validHex)])
        case .preset(let presetName):
            return XMLElement("a:prstClr", [("val", presetName.isEmpty ? "black" : presetName)])
        case .modified(let base, let transforms):
            var element = color(base)
            for transform in transforms {
                element.append(
                    XMLElement(transform.ooxmlTagName, [("val", String(transform.ooxmlThousandthsValue))])
                )
            }
            return element
        }
    }

    static func fill(_ fillStyle: FillStyle) -> XMLElement {
        switch fillStyle {
        case .none:
            return XMLElement("a:noFill")
        case .solid(let c):
            return XMLElement("a:solidFill", [], elements: [color(c)])
        case .linearGradient(let stops, let angleDegrees):
            return gradientFill(stops: stops, angleDegrees: angleDegrees)
        }
    }

    static func gradientFill(stops: [GradientStop], angleDegrees: Double) -> XMLElement {
        guard !stops.isEmpty else {
            return XMLElement("a:noFill")
        }
        var effectiveStops = stops
        if effectiveStops.count == 1, let single = effectiveStops.first {
            effectiveStops.append(GradientStop(position: 1.0, color: single.color))
        }
        let gsElements = effectiveStops.map { stop -> XMLElement in
            let pos = min(max(Int((stop.position * 100_000.0).rounded()), 0), 100_000)
            return XMLElement("a:gs", [("pos", String(pos))], elements: [color(stop.color)])
        }
        let angle = RotationAngle.degrees(angleDegrees).sixtiethsOfDegree
        return XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                XMLElement("a:gsLst", [], elements: gsElements),
                XMLElement("a:lin", [("ang", String(angle)), ("scaled", "1")])
            ]
        )
    }

    static func line(_ stroke: StrokeStyle, tagName: String = "a:ln") -> XMLElement {
        let widthEmu = max(0, stroke.width.emu)
        var children: [XMLElement] = []
        if widthEmu == 0 {
            children.append(XMLElement("a:noFill"))
        } else {
            children.append(XMLElement("a:solidFill", [], elements: [color(stroke.color)]))
        }
        if stroke.dash != .solid {
            children.append(XMLElement("a:prstDash", [("val", stroke.dash.rawValue)]))
        }
        if stroke.headArrow != .none {
            children.append(XMLElement("a:headEnd", [("type", stroke.headArrow.rawValue)]))
        }
        if stroke.tailArrow != .none {
            children.append(XMLElement("a:tailEnd", [("type", stroke.tailArrow.rawValue)]))
        }
        return XMLElement(tagName, [("w", String(widthEmu))], elements: children)
    }

    static func outerShadow(_ shadow: ShadowStyle) -> XMLElement {
        let blur = max(0, shadow.blurRadius.emu)
        let dist = max(0, shadow.distance.emu)
        let dir = RotationAngle.degrees(shadow.angleDegrees).sixtiethsOfDegree
        let shadowColor = shadow.opacityPercent < 100
            ? shadow.color.withOpacity(shadow.opacityPercent)
            : shadow.color
        return XMLElement(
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

    static func buildThemeDocument(_ theme: Theme) -> XMLDocument {
        let palette = theme.palette
        let clrScheme = XMLElement(
            "a:clrScheme",
            [("name", theme.name.isEmpty ? "Office" : theme.name)],
            elements: [
                XMLElement("a:dk1", [], elements: [DrawingMLXML.color(palette.dark1)]),
                XMLElement("a:lt1", [], elements: [DrawingMLXML.color(palette.light1)]),
                XMLElement("a:dk2", [], elements: [DrawingMLXML.color(palette.dark2)]),
                XMLElement("a:lt2", [], elements: [DrawingMLXML.color(palette.light2)]),
                XMLElement("a:accent1", [], elements: [DrawingMLXML.color(palette.accent1)]),
                XMLElement("a:accent2", [], elements: [DrawingMLXML.color(palette.accent2)]),
                XMLElement("a:accent3", [], elements: [DrawingMLXML.color(palette.accent3)]),
                XMLElement("a:accent4", [], elements: [DrawingMLXML.color(palette.accent4)]),
                XMLElement("a:accent5", [], elements: [DrawingMLXML.color(palette.accent5)]),
                XMLElement("a:accent6", [], elements: [DrawingMLXML.color(palette.accent6)]),
                XMLElement("a:hlink", [], elements: [DrawingMLXML.color(palette.hyperlink)]),
                XMLElement("a:folHlink", [], elements: [DrawingMLXML.color(palette.followedHyperlink)])
            ]
        )

        let fontScheme = XMLElement(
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
        let themeElements = XMLElement("a:themeElements", [], elements: [clrScheme, fontScheme, fmtScheme])

        let root = XMLElement(
            "a:theme",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("name", theme.name.isEmpty ? "Office Theme" : theme.name)
            ],
            elements: [
                themeElements,
                XMLElement("a:objectDefaults"),
                XMLElement("a:extraClrSchemeLst")
            ]
        )
        return XMLDocument(root: root)
    }

    private static func buildFontCollection(
        tagName: String,
        fontSet: FontSet,
        fallbackLatin: String,
        scriptOverrides: [String: String]
    ) -> XMLElement {
        let latinName = (fontSet.latin?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackLatin
        let eaName = fontSet.eastAsian?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let csName = fontSet.complexScript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var elements: [XMLElement] = [
            XMLElement("a:latin", [("typeface", latinName)]),
            XMLElement("a:ea", [("typeface", eaName)]),
            XMLElement("a:cs", [("typeface", csName)])
        ]
        for script in scriptOverrides.keys.sorted() {
            let trimmedScript = script.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedScript.isEmpty, let typeface = scriptOverrides[script] else { continue }
            elements.append(XMLElement("a:font", [("script", trimmedScript), ("typeface", typeface)]))
        }
        return XMLElement(tagName, [], elements: elements)
    }

    private static func phClr(_ transforms: [(String, Int)] = []) -> XMLElement {
        XMLElement(
            "a:schemeClr",
            [("val", "phClr")],
            elements: transforms.map { XMLElement($0.0, [("val", String($0.1))]) }
        )
    }

    private static func buildFormatScheme(name: String) -> XMLElement {
        let fill1 = XMLElement("a:solidFill", [], elements: [phClr()])
        let fill2 = XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                XMLElement("a:gsLst", [], elements: [
                    XMLElement("a:gs", [("pos", "0")], elements: [phClr([("a:lumMod", 110_000), ("a:satMod", 105_000), ("a:tint", 67_000)])]),
                    XMLElement("a:gs", [("pos", "50000")], elements: [phClr([("a:lumMod", 105_000), ("a:satMod", 103_000), ("a:tint", 73_000)])]),
                    XMLElement("a:gs", [("pos", "100000")], elements: [phClr([("a:lumMod", 105_000), ("a:satMod", 109_000), ("a:tint", 81_000)])])
                ]),
                XMLElement("a:lin", [("ang", "5400000"), ("scaled", "0")])
            ]
        )
        let fill3 = XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                XMLElement("a:gsLst", [], elements: [
                    XMLElement("a:gs", [("pos", "0")], elements: [phClr([("a:satMod", 103_000), ("a:lumMod", 102_000), ("a:tint", 94_000)])]),
                    XMLElement("a:gs", [("pos", "50000")], elements: [phClr([("a:satMod", 110_000), ("a:lumMod", 100_000), ("a:shade", 100_000)])]),
                    XMLElement("a:gs", [("pos", "100000")], elements: [phClr([("a:lumMod", 99_000), ("a:satMod", 120_000), ("a:shade", 78_000)])])
                ]),
                XMLElement("a:lin", [("ang", "5400000"), ("scaled", "0")])
            ]
        )

        func lineEntry(width: Int) -> XMLElement {
            XMLElement(
                "a:ln",
                [("w", String(width)), ("cap", "flat"), ("cmpd", "sng"), ("algn", "ctr")],
                elements: [
                    XMLElement("a:solidFill", [], elements: [phClr()]),
                    XMLElement("a:prstDash", [("val", "solid")]),
                    XMLElement("a:miter", [("lim", "800000")])
                ]
            )
        }

        let lnStyleLst = XMLElement(
            "a:lnStyleLst",
            [],
            elements: [lineEntry(width: 6_350), lineEntry(width: 12_700), lineEntry(width: 19_050)]
        )

        let shadowEffect = XMLElement(
            "a:outerShdw",
            [("blurRad", "57150"), ("dist", "19050"), ("dir", "5400000"), ("algn", "ctr"), ("rotWithShape", "0")],
            elements: [
                XMLElement("a:srgbClr", [("val", "000000")], elements: [XMLElement("a:alpha", [("val", "63000")])])
            ]
        )
        let effectStyleLst = XMLElement(
            "a:effectStyleLst",
            [],
            elements: [
                XMLElement("a:effectStyle", [], elements: [XMLElement("a:effectLst")]),
                XMLElement("a:effectStyle", [], elements: [XMLElement("a:effectLst")]),
                XMLElement("a:effectStyle", [], elements: [XMLElement("a:effectLst", [], elements: [shadowEffect])])
            ]
        )

        let bg1 = XMLElement("a:solidFill", [], elements: [phClr()])
        let bg2 = XMLElement("a:solidFill", [], elements: [phClr([("a:tint", 95_000), ("a:satMod", 170_000)])])
        let bg3 = XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                XMLElement("a:gsLst", [], elements: [
                    XMLElement("a:gs", [("pos", "0")], elements: [
                        phClr([("a:tint", 93_000), ("a:satMod", 150_000), ("a:shade", 98_000), ("a:lumMod", 102_000)])
                    ]),
                    XMLElement("a:gs", [("pos", "50000")], elements: [
                        phClr([("a:tint", 98_000), ("a:satMod", 130_000), ("a:shade", 90_000), ("a:lumMod", 103_000)])
                    ]),
                    XMLElement("a:gs", [("pos", "100000")], elements: [
                        phClr([("a:shade", 63_000), ("a:satMod", 120_000)])
                    ])
                ]),
                XMLElement("a:lin", [("ang", "5400000"), ("scaled", "0")])
            ]
        )

        return XMLElement(
            "a:fmtScheme",
            [("name", name)],
            elements: [
                XMLElement("a:fillStyleLst", [], elements: [fill1, fill2, fill3]),
                lnStyleLst,
                effectStyleLst,
                XMLElement("a:bgFillStyleLst", [], elements: [bg1, bg2, bg3])
            ]
        )
    }

    // MARK: Slide Master (ppt/slideMasters/slideMaster1.xml)

    static func buildSlideMasterDocument(
        theme: Theme,
        slideSize: SlideSize,
        layoutRelIds: [String],
        defaultLanguage: String
    ) -> XMLDocument {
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
            lstStyle: XMLElement("a:lstStyle"),
            paragraph: XMLElement("a:p", [], elements: [
                XMLElement("a:r", [], elements: [
                    XMLElement("a:rPr", [("lang", defaultLanguage)]),
                    XMLElement("a:t", text: "Click to edit Master title style")
                ]),
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let bodySp = buildPlaceholderShape(
            id: 3,
            name: "Text Placeholder 2",
            phAttributes: [("type", "body"), ("idx", "1")],
            rect: scaledRect(x: 838_200, y: 1_825_625, cx: 10_515_600, cy: 4_351_338),
            bodyAnchor: nil,
            autofit: true,
            lstStyle: XMLElement("a:lstStyle"),
            paragraph: XMLElement("a:p", [], elements: [
                XMLElement("a:pPr", [("lvl", "0")]),
                XMLElement("a:r", [], elements: [
                    XMLElement("a:rPr", [("lang", defaultLanguage)]),
                    XMLElement("a:t", text: "Click to edit Master text styles")
                ]),
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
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
            paragraph: XMLElement("a:p", [], elements: [
                XMLElement(
                    "a:fld",
                    [("id", "{16B19621-2A1D-4D73-B945-9E41AE23B587}"), ("type", "datetimeFigureOut")],
                    elements: [
                        XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                        XMLElement("a:t", text: "1980-01-01")
                    ]
                ),
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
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
            paragraph: XMLElement("a:p", [], elements: [
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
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
            paragraph: XMLElement("a:p", [], elements: [
                XMLElement(
                    "a:fld",
                    [("id", "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}"), ("type", "slidenum")],
                    elements: [
                        XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                        XMLElement("a:t", text: "‹#›")
                    ]
                ),
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let bg = XMLElement("p:bg", [], elements: [
            XMLElement("p:bgRef", [("idx", "1001")], elements: [
                XMLElement("a:schemeClr", [("val", "bg1")])
            ])
        ])

        let spTree = XMLElement(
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

        let cSld = XMLElement("p:cSld", [], elements: [bg, spTree])
        let clrMap = buildColorMapElement(isDarkMaster: theme.usesDarkMasterBackground)

        let sldLayoutIdLst = XMLElement(
            "p:sldLayoutIdLst",
            [],
            elements: layoutRelIds.enumerated().map { idx, relId in
                XMLElement(
                    "p:sldLayoutId",
                    [("id", String(UInt64(2_147_483_649) + UInt64(idx))), ("r:id", relId)]
                )
            }
        )

        let txStyles = buildMasterTextStyles(defaultLanguage: defaultLanguage)

        let root = XMLElement(
            "p:sldMaster",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: [cSld, clrMap, sldLayoutIdLst, txStyles]
        )
        return XMLDocument(root: root)
    }

    // MARK: Slide Layouts (ppt/slideLayouts/slideLayout1..11.xml)

    static func buildSlideLayoutDocument(
        kind: SlideLayoutKind,
        slideSize: SlideSize,
        defaultLanguage: String
    ) -> XMLDocument {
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

        var shapes: [XMLElement] = [rootGroupNonVisualProps(), rootGroupShapeProps()]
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
            listStyleChildren: [XMLElement] = []
        ) {
            var bodyAttrs: [(String, String)] = []
            if vertical {
                bodyAttrs.append(("vert", "eaVert"))
            }
            if let anchor {
                bodyAttrs.append(("anchor", anchor))
            }
            let shape = XMLElement(
                "p:sp",
                [],
                elements: [
                    XMLElement("p:nvSpPr", [], elements: [
                        XMLElement("p:cNvPr", [("id", String(nextId)), ("name", name)]),
                        XMLElement("p:cNvSpPr", [], elements: [XMLElement("a:spLocks", [("noGrp", "1")])]),
                        XMLElement("p:nvPr", [], elements: [XMLElement("p:ph", ph)])
                    ]),
                    XMLElement("p:spPr", [], elements: [
                        rectTransformElement(rect: scaledRect(x: x, y: y, cx: cx, cy: cy)),
                        XMLElement("a:prstGeom", [("prst", "rect")], elements: [XMLElement("a:avLst")])
                    ]),
                    XMLElement("p:txBody", [], elements: [
                        XMLElement("a:bodyPr", bodyAttrs),
                        XMLElement("a:lstStyle", [], elements: listStyleChildren),
                        XMLElement("a:p", [], elements: [
                            XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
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
                    XMLElement("a:lvl1pPr", [("algn", "ctr")], elements: [
                        XMLElement("a:defRPr", [("sz", "5400")])
                    ])
                ]
            )
            addLayoutPlaceholder(
                name: "Subtitle 2",
                ph: [("type", "subTitle"), ("idx", "1")],
                x: 1_524_000, y: 3_602_038, cx: 9_144_000, cy: 1_655_762,
                listStyleChildren: [
                    XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0"), ("algn", "ctr")], elements: [
                        XMLElement("a:buNone"),
                        XMLElement("a:defRPr", [("sz", "2400")], elements: [
                            XMLElement("a:solidFill", [], elements: [
                                XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                                    XMLElement("a:tint", [("val", "75000")])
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
                    XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0")], elements: [
                        XMLElement("a:buNone"),
                        XMLElement("a:defRPr", [("sz", "2400")], elements: [
                            XMLElement("a:solidFill", [], elements: [
                                XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                                    XMLElement("a:tint", [("val", "75000")])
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
                    XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0")], elements: [
                        XMLElement("a:buNone"),
                        XMLElement("a:defRPr", [("sz", "1600")])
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
                    XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0")], elements: [
                        XMLElement("a:buNone"),
                        XMLElement("a:defRPr", [("sz", "1600")])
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

        let cSld = XMLElement(
            "p:cSld",
            [("name", kind.displayName)],
            elements: [XMLElement("p:spTree", [], elements: shapes)]
        )
        let clrMapOvr = XMLElement("p:clrMapOvr", [], elements: [XMLElement("a:masterClrMapping")])

        let root = XMLElement(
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
        return XMLDocument(root: root)
    }

    // MARK: Notes Master (ppt/notesMasters/notesMaster1.xml)

    static func buildNotesMasterDocument(defaultLanguage: String) -> XMLDocument {
        let hdrSp = buildPlaceholderShape(
            id: 2,
            name: "Header Placeholder 1",
            phAttributes: [("type", "hdr"), ("sz", "quarter")],
            rect: (685_800, 457_200, 2_971_800, 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "l"),
            paragraph: XMLElement("a:p", [], elements: [XMLElement("a:endParaRPr", [("lang", defaultLanguage)])])
        )

        let dtSp = buildPlaceholderShape(
            id: 3,
            name: "Date Placeholder 2",
            phAttributes: [("type", "dt"), ("idx", "1"), ("sz", "quarter")],
            rect: (3_886_200, 457_200, 2_286_000, 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "r"),
            paragraph: XMLElement("a:p", [], elements: [
                XMLElement(
                    "a:fld",
                    [("id", "{16B19621-2A1D-4D73-B945-9E41AE23B587}"), ("type", "datetimeFigureOut")],
                    elements: [
                        XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                        XMLElement("a:t", text: "1980-01-01")
                    ]
                ),
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let sldImgSp = XMLElement(
            "p:sp",
            [],
            elements: [
                XMLElement("p:nvSpPr", [], elements: [
                    XMLElement("p:cNvPr", [("id", "4"), ("name", "Slide Image Placeholder 3")]),
                    XMLElement("p:cNvSpPr", [], elements: [
                        XMLElement("a:spLocks", [("noGrp", "1"), ("noRot", "1"), ("noChangeAspect", "1")])
                    ]),
                    XMLElement("p:nvPr", [], elements: [
                        XMLElement("p:ph", [("type", "sldImg"), ("idx", "2")])
                    ])
                ]),
                XMLElement("p:spPr", [], elements: [
                    rectTransformElement(rect: (1_143_000, 1_085_850, 4_572_000, 2_571_750)),
                    XMLElement("a:prstGeom", [("prst", "rect")], elements: [XMLElement("a:avLst")]),
                    XMLElement("a:noFill"),
                    XMLElement("a:ln", [("w", "12700")], elements: [
                        XMLElement("a:solidFill", [], elements: [XMLElement("a:prstClr", [("val", "black")])])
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
            lstStyle: XMLElement("a:lstStyle"),
            paragraph: XMLElement("a:p", [], elements: [
                XMLElement("a:pPr", [("lvl", "0")]),
                XMLElement("a:r", [], elements: [
                    XMLElement("a:rPr", [("lang", defaultLanguage)]),
                    XMLElement("a:t", text: "Click to edit Master notes style")
                ]),
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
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
            paragraph: XMLElement("a:p", [], elements: [XMLElement("a:endParaRPr", [("lang", defaultLanguage)])])
        )

        let sldNumSp = buildPlaceholderShape(
            id: 7,
            name: "Slide Number Placeholder 6",
            phAttributes: [("type", "sldNum"), ("idx", "5"), ("sz", "quarter")],
            rect: (3_886_200, 8_321_038, 2_286_000, 365_125),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "r"),
            paragraph: XMLElement("a:p", [], elements: [
                XMLElement(
                    "a:fld",
                    [("id", "{CF27C6D7-9666-7C43-ADF2-B63D97DB3ABE}"), ("type", "slidenum")],
                    elements: [
                        XMLElement("a:rPr", [("lang", defaultLanguage), ("smtClean", "0")]),
                        XMLElement("a:t", text: "‹#›")
                    ]
                ),
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        )

        let bg = XMLElement("p:bg", [], elements: [
            XMLElement("p:bgRef", [("idx", "1001")], elements: [
                XMLElement("a:schemeClr", [("val", "bg1")])
            ])
        ])

        let spTree = XMLElement(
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

        let cSld = XMLElement("p:cSld", [], elements: [bg, spTree])
        let clrMap = buildColorMapElement(isDarkMaster: false)
        let notesStyle = buildTextListStyle(tagName: "p:notesStyle", defaultLanguage: defaultLanguage, baseSizeHundredths: 1200)

        let root = XMLElement(
            "p:notesMaster",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: [cSld, clrMap, notesStyle]
        )
        return XMLDocument(root: root)
    }

    // MARK: Presentation Default Text Style & Package Property Parts

    static func buildDefaultTextStyle(defaultLanguage: String) -> XMLElement {
        buildTextListStyle(tagName: "p:defaultTextStyle", defaultLanguage: defaultLanguage, baseSizeHundredths: 1800)
    }

    static func buildPresentationPropertiesDocument() -> XMLDocument {
        XMLDocument(
            root: XMLElement(
                "p:presentationPr",
                [
                    ("xmlns:a", OPCNamespaces.drawingML),
                    ("xmlns:r", OPCNamespaces.relationships),
                    ("xmlns:p", OPCNamespaces.presentationML)
                ]
            )
        )
    }

    static func buildViewPropertiesDocument() -> XMLDocument {
        let scale = XMLElement("p:scale", [], elements: [
            XMLElement("a:sx", [("n", "100"), ("d", "100")]),
            XMLElement("a:sy", [("n", "100"), ("d", "100")])
        ])
        let cViewPrScale = XMLElement("p:cViewPr", [("varScale", "1")], elements: [
            scale,
            XMLElement("p:origin", [("x", "0"), ("y", "0")])
        ])
        let notesViewPr = XMLElement("p:cViewPr", [], elements: [
            scale,
            XMLElement("p:origin", [("x", "0"), ("y", "0")])
        ])

        let root = XMLElement(
            "p:viewPr",
            [
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships),
                ("xmlns:p", OPCNamespaces.presentationML)
            ],
            elements: [
                XMLElement("p:normalViewPr", [], elements: [
                    XMLElement("p:restoredLeft", [("sz", "15620")]),
                    XMLElement("p:restoredTop", [("sz", "94660")])
                ]),
                XMLElement("p:slideViewPr", [], elements: [
                    XMLElement("p:cSldViewPr", [], elements: [
                        cViewPrScale,
                        XMLElement("p:guideLst")
                    ])
                ]),
                XMLElement("p:notesTextViewPr", [], elements: [notesViewPr]),
                XMLElement("p:gridSpacing", [("cx", "72008"), ("cy", "72008")])
            ]
        )
        return XMLDocument(root: root)
    }

    static func buildTableStylesDocument() -> XMLDocument {
        XMLDocument(
            root: XMLElement(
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
    ) -> XMLDocument {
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

        var children: [XMLElement] = []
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
        children.append(XMLElement("cp:revision", text: "1"))
        children.append(XMLElement("dcterms:created", [("xsi:type", "dcterms:W3CDTF")], text: createdString))
        children.append(XMLElement("dcterms:modified", [("xsi:type", "dcterms:W3CDTF")], text: modifiedString))
        if let category = properties.category {
            children.append(DrawingMLXML.textElement("cp:category", text: category))
        }

        let root = XMLElement(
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
        return XMLDocument(root: root)
    }

    static func buildExtendedPropertiesDocument(
        presentation: Presentation,
        generatorName: String
    ) -> XMLDocument {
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
        var children: [XMLElement] = [
            XMLElement("TotalTime", text: "0"),
            XMLElement("Words", text: String(wordCount)),
            DrawingMLXML.textElement("Application", text: appName),
            XMLElement("PresentationFormat", text: formatName),
            XMLElement("Paragraphs", text: String(paragraphCount)),
            XMLElement("Slides", text: String(presentation.slides.count)),
            XMLElement("Notes", text: String(notesCount)),
            XMLElement("HiddenSlides", text: String(hiddenCount)),
            XMLElement("MMClips", text: "0"),
            XMLElement("ScaleCrop", text: "false")
        ]
        if let company = presentation.properties.company {
            children.append(DrawingMLXML.textElement("Company", text: company))
        }
        children.append(contentsOf: [
            XMLElement("LinksUpToDate", text: "false"),
            XMLElement("SharedDoc", text: "false"),
            XMLElement("HyperlinksChanged", text: "false"),
            XMLElement("AppVersion", text: "16.0000")
        ])

        let root = XMLElement(
            "Properties",
            [
                ("xmlns", "http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"),
                ("xmlns:vt", "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes")
            ],
            elements: children
        )
        return XMLDocument(root: root)
    }

    // MARK: Private Shared Helpers

    static func rootGroupNonVisualProps() -> XMLElement {
        XMLElement("p:nvGrpSpPr", [], elements: [
            XMLElement("p:cNvPr", [("id", "1"), ("name", "")]),
            XMLElement("p:cNvGrpSpPr"),
            XMLElement("p:nvPr")
        ])
    }

    static func rootGroupShapeProps() -> XMLElement {
        XMLElement("p:grpSpPr", [], elements: [
            XMLElement("a:xfrm", [], elements: [
                XMLElement("a:off", [("x", "0"), ("y", "0")]),
                XMLElement("a:ext", [("cx", "0"), ("cy", "0")]),
                XMLElement("a:chOff", [("x", "0"), ("y", "0")]),
                XMLElement("a:chExt", [("cx", "0"), ("cy", "0")])
            ])
        ])
    }

    private static func rectTransformElement(rect: (Int64, Int64, Int64, Int64)) -> XMLElement {
        XMLElement("a:xfrm", [], elements: [
            XMLElement("a:off", [("x", String(rect.0)), ("y", String(rect.1))]),
            XMLElement("a:ext", [("cx", String(max(0, rect.2))), ("cy", String(max(0, rect.3)))])
        ])
    }

    private static func buildPlaceholderShape(
        id: Int,
        name: String,
        phAttributes: [(String, String)],
        rect: (Int64, Int64, Int64, Int64),
        bodyAnchor: String?,
        autofit: Bool,
        lstStyle: XMLElement,
        paragraph: XMLElement
    ) -> XMLElement {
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
        let bodyChildren: [XMLElement] = autofit ? [XMLElement("a:normAutofit")] : []

        return XMLElement(
            "p:sp",
            [],
            elements: [
                XMLElement("p:nvSpPr", [], elements: [
                    XMLElement("p:cNvPr", [("id", String(id)), ("name", name)]),
                    XMLElement("p:cNvSpPr", [], elements: [XMLElement("a:spLocks", [("noGrp", "1")])]),
                    XMLElement("p:nvPr", [], elements: [XMLElement("p:ph", phAttributes)])
                ]),
                XMLElement("p:spPr", [], elements: [
                    rectTransformElement(rect: rect),
                    XMLElement("a:prstGeom", [("prst", "rect")], elements: [XMLElement("a:avLst")])
                ]),
                XMLElement("p:txBody", [], elements: [
                    XMLElement("a:bodyPr", bodyAttrs, elements: bodyChildren),
                    lstStyle,
                    paragraph
                ])
            ]
        )
    }

    private static func buildFooterMetaListStyle(alignment: String) -> XMLElement {
        XMLElement("a:lstStyle", [], elements: [
            XMLElement("a:lvl1pPr", [("algn", alignment)], elements: [
                XMLElement("a:defRPr", [("sz", "1200")], elements: [
                    XMLElement("a:solidFill", [], elements: [
                        XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                            XMLElement("a:tint", [("val", "75000")])
                        ])
                    ])
                ])
            ])
        ])
    }

    private static func buildColorMapElement(isDarkMaster: Bool) -> XMLElement {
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
        return XMLElement("p:clrMap", attrs)
    }

    private static func buildMasterTextStyles(defaultLanguage: String) -> XMLElement {
        let titleStyle = XMLElement("p:titleStyle", [], elements: [
            XMLElement(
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
                    XMLElement("a:spcBef", [], elements: [XMLElement("a:spcPct", [("val", "0")])]),
                    XMLElement("a:buNone"),
                    XMLElement("a:defRPr", [("sz", "3800"), ("kern", "1200")], elements: [
                        XMLElement("a:solidFill", [], elements: [XMLElement("a:schemeClr", [("val", "tx1")])]),
                        XMLElement("a:latin", [("typeface", "+mj-lt")]),
                        XMLElement("a:ea", [("typeface", "+mj-ea")]),
                        XMLElement("a:cs", [("typeface", "+mj-cs")])
                    ])
                ]
            )
        ])

        let bodySizes = [2800, 2400, 2000, 1800, 1800, 1800, 1800, 1800, 1800]
        let bodySpacings = [1000, 800, 600, 400, 400, 400, 400, 400, 400]
        var bodyLevels: [XMLElement] = []
        for idx in 0..<9 {
            let marL = 228_600 + idx * 457_200
            bodyLevels.append(
                XMLElement(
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
                        XMLElement("a:spcBef", [], elements: [XMLElement("a:spcPts", [("val", String(bodySpacings[idx]))])]),
                        XMLElement("a:buFont", [("typeface", "Arial"), ("panose", "020B0604020202020204"), ("pitchFamily", "34"), ("charset", "0")]),
                        XMLElement("a:buChar", [("char", "•")]),
                        XMLElement("a:defRPr", [("sz", String(bodySizes[idx])), ("kern", "1200")], elements: [
                            XMLElement("a:solidFill", [], elements: [XMLElement("a:schemeClr", [("val", "tx1")])]),
                            XMLElement("a:latin", [("typeface", "+mn-lt")]),
                            XMLElement("a:ea", [("typeface", "+mn-ea")]),
                            XMLElement("a:cs", [("typeface", "+mn-cs")])
                        ])
                    ]
                )
            )
        }
        let bodyStyle = XMLElement("p:bodyStyle", [], elements: bodyLevels)
        let otherStyle = buildTextListStyle(tagName: "p:otherStyle", defaultLanguage: defaultLanguage, baseSizeHundredths: 1800)

        return XMLElement("p:txStyles", [], elements: [titleStyle, bodyStyle, otherStyle])
    }

    private static func buildTextListStyle(
        tagName: String,
        defaultLanguage: String,
        baseSizeHundredths: Int
    ) -> XMLElement {
        var children: [XMLElement] = [
            XMLElement("a:defPPr", [], elements: [
                XMLElement("a:defRPr", [("lang", defaultLanguage)])
            ])
        ]
        for idx in 0..<9 {
            let marL = idx * 457_200
            children.append(
                XMLElement(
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
                        XMLElement("a:defRPr", [("sz", String(baseSizeHundredths)), ("kern", "1200")], elements: [
                            XMLElement("a:solidFill", [], elements: [XMLElement("a:schemeClr", [("val", "tx1")])]),
                            XMLElement("a:latin", [("typeface", "+mn-lt")]),
                            XMLElement("a:ea", [("typeface", "+mn-ea")]),
                            XMLElement("a:cs", [("typeface", "+mn-cs")])
                        ])
                    ]
                )
            )
        }
        return XMLElement(tagName, [], elements: children)
    }

    private static func formatISO8601UTC(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
