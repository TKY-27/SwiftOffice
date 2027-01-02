import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Slide Master, Slide Layouts, and Shared Master/Layout XML Helpers

extension ThemeAndMasterSerializer {
    private static func scaledSlideRect(
        x: Int64,
        y: Int64,
        cx: Int64,
        cy: Int64,
        slideSize: OfficeSize
    ) -> (Int64, Int64, Int64, Int64) {
        let sx = slideSize.width.emu > 0 ? Double(slideSize.width.emu) / widescreenWidthEmu : 1.0
        let sy = slideSize.height.emu > 0 ? Double(slideSize.height.emu) / widescreenHeightEmu : 1.0
        return (
            Int64((Double(x) * sx).rounded()),
            Int64((Double(y) * sy).rounded()),
            Int64((Double(cx) * sx).rounded()),
            Int64((Double(cy) * sy).rounded())
        )
    }

    // MARK: Slide Master (ppt/slideMasters/slideMaster1.xml)

    static func buildSlideMasterDocument(
        theme: Theme,
        slideSize: OfficeSize,
        layoutRelIds: [String],
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLDocument {
        let (titleSp, bodySp) = buildSlideMasterPrimaryPlaceholders(
            slideSize: slideSize,
            defaultLanguage: defaultLanguage
        )
        let (dtSp, ftrSp, sldNumSp) = buildSlideMasterFooterPlaceholders(
            slideSize: slideSize,
            defaultLanguage: defaultLanguage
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

    private static func buildSlideMasterPrimaryPlaceholders(
        slideSize: OfficeSize,
        defaultLanguage: String
    ) -> (SwiftOfficeCore.XMLElement, SwiftOfficeCore.XMLElement) {
        let endPara = SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
        let titleSp = buildPlaceholderShape(
            id: 2,
            name: "Title Placeholder 1",
            phAttributes: [("type", "title")],
            rect: scaledSlideRect(x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563, slideSize: slideSize),
            bodyAnchor: "ctr",
            autofit: true,
            lstStyle: SwiftOfficeCore.XMLElement("a:lstStyle"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement("a:r", [], elements: [
                    SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage)]),
                    SwiftOfficeCore.XMLElement("a:t", text: "Click to edit Master title style")
                ]),
                endPara
            ])
        )

        let bodySp = buildPlaceholderShape(
            id: 3,
            name: "Text Placeholder 2",
            phAttributes: [("type", "body"), ("idx", "1")],
            rect: scaledSlideRect(x: 838_200, y: 1_825_625, cx: 10_515_600, cy: 4_351_338, slideSize: slideSize),
            bodyAnchor: nil,
            autofit: true,
            lstStyle: SwiftOfficeCore.XMLElement("a:lstStyle"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement("a:pPr", [("lvl", "0")]),
                SwiftOfficeCore.XMLElement("a:r", [], elements: [
                    SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage)]),
                    SwiftOfficeCore.XMLElement("a:t", text: "Click to edit Master text styles")
                ]),
                endPara
            ])
        )
        return (titleSp, bodySp)
    }

    private static func buildSlideMasterFooterPlaceholders(
        slideSize: OfficeSize,
        defaultLanguage: String
    ) -> (SwiftOfficeCore.XMLElement, SwiftOfficeCore.XMLElement, SwiftOfficeCore.XMLElement) {
        let endPara = SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
        let dtSp = buildPlaceholderShape(
            id: 4,
            name: "Date Placeholder 3",
            phAttributes: [("type", "dt"), ("idx", "2"), ("sz", "half")],
            rect: scaledSlideRect(x: 838_200, y: 6_356_350, cx: 2_743_200, cy: 365_125, slideSize: slideSize),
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
                endPara
            ])
        )

        let ftrSp = buildPlaceholderShape(
            id: 5,
            name: "Footer Placeholder 4",
            phAttributes: [("type", "ftr"), ("idx", "3"), ("sz", "quarter")],
            rect: scaledSlideRect(x: 4_038_600, y: 6_356_350, cx: 4_114_800, cy: 365_125, slideSize: slideSize),
            bodyAnchor: "ctr",
            autofit: false,
            lstStyle: buildFooterMetaListStyle(alignment: "ctr"),
            paragraph: SwiftOfficeCore.XMLElement("a:p", [], elements: [endPara])
        )

        let sldNumSp = buildPlaceholderShape(
            id: 6,
            name: "Slide Number Placeholder 5",
            phAttributes: [("type", "sldNum"), ("idx", "4"), ("sz", "quarter")],
            rect: scaledSlideRect(x: 8_610_600, y: 6_356_350, cx: 2_743_200, cy: 365_125, slideSize: slideSize),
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
        return (dtSp, ftrSp, sldNumSp)
    }

    // MARK: Slide Layouts (ppt/slideLayouts/slideLayout1..11.xml)

    private struct SlideLayoutShapeBuilder {
        let slideSize: OfficeSize
        let defaultLanguage: String
        var shapes: [SwiftOfficeCore.XMLElement]
        var nextId: Int = 2

        init(slideSize: OfficeSize, defaultLanguage: String) {
            self.slideSize = slideSize
            self.defaultLanguage = defaultLanguage
            self.shapes = [rootGroupNonVisualProps(), rootGroupShapeProps()]
        }

        mutating func addPlaceholder(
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
            if vertical { bodyAttrs.append(("vert", "eaVert")) }
            if let anchor { bodyAttrs.append(("anchor", anchor)) }

            let spLocks = SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])
            let rectGeom = SwiftOfficeCore.XMLElement(
                "a:prstGeom",
                [("prst", "rect")],
                elements: [SwiftOfficeCore.XMLElement("a:avLst")]
            )
            let rect = scaledSlideRect(x: x, y: y, cx: cx, cy: cy, slideSize: slideSize)
            let shape = SwiftOfficeCore.XMLElement(
                "p:sp",
                [],
                elements: [
                    SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [
                        SwiftOfficeCore.XMLElement("p:cNvPr", [("id", String(nextId)), ("name", name)]),
                        SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [spLocks]),
                        SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [SwiftOfficeCore.XMLElement("p:ph", ph)])
                    ]),
                    SwiftOfficeCore.XMLElement("p:spPr", [], elements: [
                        rectTransformElement(rect: rect),
                        rectGeom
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
    }

    static func buildSlideLayoutDocument(
        kind: SlideLayoutKind,
        slideSize: OfficeSize,
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLDocument {
        var builder = SlideLayoutShapeBuilder(slideSize: slideSize, defaultLanguage: defaultLanguage)
        appendLayoutPlaceholders(for: kind, into: &builder)

        // Standard footer metadata placeholders on every layout
        builder.addPlaceholder(
            name: "Date Placeholder \(builder.nextId - 1)",
            ph: [("type", "dt"), ("idx", "10"), ("sz", "half")],
            x: 838_200, y: 6_356_350, cx: 2_743_200, cy: 365_125
        )
        builder.addPlaceholder(
            name: "Footer Placeholder \(builder.nextId - 1)",
            ph: [("type", "ftr"), ("idx", "11"), ("sz", "quarter")],
            x: 4_038_600, y: 6_356_350, cx: 4_114_800, cy: 365_125
        )
        builder.addPlaceholder(
            name: "Slide Number Placeholder \(builder.nextId - 1)",
            ph: [("type", "sldNum"), ("idx", "12"), ("sz", "quarter")],
            x: 8_610_600, y: 6_356_350, cx: 2_743_200, cy: 365_125
        )

        let cSld = SwiftOfficeCore.XMLElement(
            "p:cSld",
            [("name", kind.displayName)],
            elements: [SwiftOfficeCore.XMLElement("p:spTree", [], elements: builder.shapes)]
        )
        let clrMapOvr = SwiftOfficeCore.XMLElement(
            "p:clrMapOvr",
            [],
            elements: [SwiftOfficeCore.XMLElement("a:masterClrMapping")]
        )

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

    private static func appendLayoutPlaceholders(
        for kind: SlideLayoutKind,
        into builder: inout SlideLayoutShapeBuilder
    ) {
        switch kind {
        case .titleSlide, .titleAndContent, .sectionHeader, .twoContent, .comparison, .titleOnly, .blank:
            appendPrimaryLayoutPlaceholders(for: kind, into: &builder)
        case .contentWithCaption, .pictureWithCaption, .titleAndVerticalText, .verticalTitleAndText:
            appendCaptionAndVerticalLayoutPlaceholders(for: kind, into: &builder)
        }
    }

    private static func mutedSubtitleListStyle(centered: Bool) -> [SwiftOfficeCore.XMLElement] {
        var attrs: [(String, String)] = [("marL", "0"), ("indent", "0")]
        if centered { attrs.append(("algn", "ctr")) }
        let tintedFill = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
            SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                SwiftOfficeCore.XMLElement("a:tint", [("val", "75000")])
            ])
        ])
        return [
            SwiftOfficeCore.XMLElement("a:lvl1pPr", attrs, elements: [
                SwiftOfficeCore.XMLElement("a:buNone"),
                SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "2400")], elements: [tintedFill])
            ])
        ]
    }

    private static func appendPrimaryLayoutPlaceholders(
        for kind: SlideLayoutKind,
        into builder: inout SlideLayoutShapeBuilder
    ) {
        switch kind {
        case .titleSlide:
            builder.addPlaceholder(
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
            builder.addPlaceholder(
                name: "Subtitle 2",
                ph: [("type", "subTitle"), ("idx", "1")],
                x: 1_524_000, y: 3_602_038, cx: 9_144_000, cy: 1_655_762,
                listStyleChildren: mutedSubtitleListStyle(centered: true)
            )
        case .titleAndContent:
            builder.addPlaceholder(
                name: "Title 1", ph: [("type", "title")],
                x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563
            )
            builder.addPlaceholder(
                name: "Content Placeholder 2", ph: [("idx", "1")],
                x: 838_200, y: 1_825_625, cx: 10_515_600, cy: 4_351_338
            )
        case .sectionHeader:
            builder.addPlaceholder(
                name: "Title 1", ph: [("type", "title")],
                x: 831_850, y: 1_709_738, cx: 10_515_600, cy: 2_852_737, anchor: "b"
            )
            builder.addPlaceholder(
                name: "Text Placeholder 2", ph: [("type", "body"), ("idx", "1")],
                x: 831_850, y: 4_589_463, cx: 10_515_600, cy: 1_500_187,
                listStyleChildren: mutedSubtitleListStyle(centered: false)
            )
        case .twoContent:
            builder.addPlaceholder(name: "Title 1", ph: [("type", "title")], x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563)
            builder.addPlaceholder(
                name: "Content Placeholder 2", ph: [("sz", "half"), ("idx", "1")],
                x: 838_200, y: 1_825_625, cx: 5_181_600, cy: 4_351_338
            )
            builder.addPlaceholder(
                name: "Content Placeholder 3", ph: [("sz", "half"), ("idx", "2")],
                x: 6_172_200, y: 1_825_625, cx: 5_181_600, cy: 4_351_338
            )
        case .comparison:
            builder.addPlaceholder(name: "Title 1", ph: [("type", "title")], x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563)
            builder.addPlaceholder(
                name: "Text Placeholder 2", ph: [("type", "body"), ("sz", "half"), ("idx", "1")],
                x: 838_200, y: 1_825_625, cx: 5_181_600, cy: 782_638
            )
            builder.addPlaceholder(
                name: "Content Placeholder 3", ph: [("sz", "half"), ("idx", "2")],
                x: 838_200, y: 2_608_263, cx: 5_181_600, cy: 3_568_700
            )
            builder.addPlaceholder(
                name: "Text Placeholder 4", ph: [("type", "body"), ("sz", "half"), ("idx", "3")],
                x: 6_172_200, y: 1_825_625, cx: 5_181_600, cy: 782_638
            )
            builder.addPlaceholder(
                name: "Content Placeholder 5", ph: [("sz", "half"), ("idx", "4")],
                x: 6_172_200, y: 2_608_263, cx: 5_181_600, cy: 3_568_700
            )
        case .titleOnly:
            builder.addPlaceholder(name: "Title 1", ph: [("type", "title")], x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563)
        default:
            break
        }
    }

    private static func captionTextListStyle() -> [SwiftOfficeCore.XMLElement] {
        [
            SwiftOfficeCore.XMLElement("a:lvl1pPr", [("marL", "0"), ("indent", "0")], elements: [
                SwiftOfficeCore.XMLElement("a:buNone"),
                SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "1600")])
            ])
        ]
    }

    private static func appendCaptionAndVerticalLayoutPlaceholders(
        for kind: SlideLayoutKind,
        into builder: inout SlideLayoutShapeBuilder
    ) {
        switch kind {
        case .contentWithCaption:
            builder.addPlaceholder(name: "Title 1", ph: [("type", "title")], x: 839_788, y: 457_200, cx: 3_932_237, cy: 1_600_200)
            builder.addPlaceholder(
                name: "Content Placeholder 2", ph: [("sz", "half"), ("idx", "1")],
                x: 4_964_113, y: 457_200, cx: 6_389_687, cy: 5_719_763
            )
            builder.addPlaceholder(
                name: "Text Placeholder 3", ph: [("type", "body"), ("sz", "half"), ("idx", "2")],
                x: 839_788, y: 2_190_750, cx: 3_932_237, cy: 3_986_213,
                listStyleChildren: captionTextListStyle()
            )
        case .pictureWithCaption:
            builder.addPlaceholder(name: "Title 1", ph: [("type", "title")], x: 839_788, y: 457_200, cx: 3_932_237, cy: 1_600_200)
            builder.addPlaceholder(
                name: "Picture Placeholder 2", ph: [("type", "pic"), ("idx", "1")],
                x: 4_964_113, y: 457_200, cx: 6_389_687, cy: 5_719_763
            )
            builder.addPlaceholder(
                name: "Text Placeholder 3", ph: [("type", "body"), ("sz", "quarter"), ("idx", "2")],
                x: 839_788, y: 2_190_750, cx: 3_932_237, cy: 3_986_213,
                listStyleChildren: captionTextListStyle()
            )
        case .titleAndVerticalText:
            builder.addPlaceholder(name: "Title 1", ph: [("type", "title")], x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563)
            builder.addPlaceholder(
                name: "Vertical Text Placeholder 2", ph: [("type", "body"), ("orient", "vert"), ("idx", "1")],
                x: 838_200, y: 1_825_625, cx: 10_515_600, cy: 4_351_338, vertical: true
            )
        case .verticalTitleAndText:
            builder.addPlaceholder(
                name: "Vertical Title 1", ph: [("type", "title"), ("orient", "vert")],
                x: 8_724_900, y: 365_125, cx: 2_628_900, cy: 5_811_838, vertical: true
            )
            builder.addPlaceholder(
                name: "Vertical Text Placeholder 2",
                ph: [("type", "body"), ("orient", "vert"), ("sz", "half"), ("idx", "1")],
                x: 838_200, y: 365_125, cx: 7_734_300, cy: 5_811_838, vertical: true
            )
        default:
            break
        }
    }

    // MARK: Shared Master and Layout XML Builders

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

    static func rectTransformElement(rect: (Int64, Int64, Int64, Int64)) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("a:xfrm", [], elements: [
            SwiftOfficeCore.XMLElement("a:off", [("x", String(rect.0)), ("y", String(rect.1))]),
            SwiftOfficeCore.XMLElement("a:ext", [("cx", String(max(0, rect.2))), ("cy", String(max(0, rect.3)))])
        ])
    }

    static func buildPlaceholderShape(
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
        let spLocks = SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])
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
                    SwiftOfficeCore.XMLElement("p:cNvPr", [("id", String(id)), ("name", name)]),
                    SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [spLocks]),
                    SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [SwiftOfficeCore.XMLElement("p:ph", phAttributes)])
                ]),
                SwiftOfficeCore.XMLElement("p:spPr", [], elements: [
                    rectTransformElement(rect: rect),
                    rectGeom
                ]),
                SwiftOfficeCore.XMLElement("p:txBody", [], elements: [
                    SwiftOfficeCore.XMLElement("a:bodyPr", bodyAttrs, elements: bodyChildren),
                    lstStyle,
                    paragraph
                ])
            ]
        )
    }

    static func buildFooterMetaListStyle(alignment: String) -> SwiftOfficeCore.XMLElement {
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

    static func buildColorMapElement(isDarkMaster: Bool) -> SwiftOfficeCore.XMLElement {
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

    static func buildMasterTextStyles(defaultLanguage: String) -> SwiftOfficeCore.XMLElement {
        let tx1Fill = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
            SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")])
        ])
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
                    SwiftOfficeCore.XMLElement("a:spcBef", [], elements: [
                        SwiftOfficeCore.XMLElement("a:spcPct", [("val", "0")])
                    ]),
                    SwiftOfficeCore.XMLElement("a:buNone"),
                    SwiftOfficeCore.XMLElement("a:defRPr", [("sz", "3800"), ("kern", "1200")], elements: [
                        tx1Fill,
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
                        SwiftOfficeCore.XMLElement("a:spcBef", [], elements: [
                            SwiftOfficeCore.XMLElement("a:spcPts", [("val", String(bodySpacings[idx]))])
                        ]),
                        SwiftOfficeCore.XMLElement("a:buFont", [
                            ("typeface", "Arial"),
                            ("panose", "020B0604020202020204"),
                            ("pitchFamily", "34"),
                            ("charset", "0")
                        ]),
                        SwiftOfficeCore.XMLElement("a:buChar", [("char", "•")]),
                        SwiftOfficeCore.XMLElement("a:defRPr", [("sz", String(bodySizes[idx])), ("kern", "1200")], elements: [
                            tx1Fill,
                            SwiftOfficeCore.XMLElement("a:latin", [("typeface", "+mn-lt")]),
                            SwiftOfficeCore.XMLElement("a:ea", [("typeface", "+mn-ea")]),
                            SwiftOfficeCore.XMLElement("a:cs", [("typeface", "+mn-cs")])
                        ])
                    ]
                )
            )
        }
        let bodyStyle = SwiftOfficeCore.XMLElement("p:bodyStyle", [], elements: bodyLevels)
        let otherStyle = buildTextListStyle(
            tagName: "p:otherStyle",
            defaultLanguage: defaultLanguage,
            baseSizeHundredths: 1800
        )

        return SwiftOfficeCore.XMLElement("p:txStyles", [], elements: [titleStyle, bodyStyle, otherStyle])
    }

    static func buildTextListStyle(
        tagName: String,
        defaultLanguage: String,
        baseSizeHundredths: Int
    ) -> SwiftOfficeCore.XMLElement {
        let tx1Fill = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
            SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")])
        ])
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
                        SwiftOfficeCore.XMLElement(
                            "a:defRPr",
                            [("sz", String(baseSizeHundredths)), ("kern", "1200")],
                            elements: [
                                tx1Fill,
                                SwiftOfficeCore.XMLElement("a:latin", [("typeface", "+mn-lt")]),
                                SwiftOfficeCore.XMLElement("a:ea", [("typeface", "+mn-ea")]),
                                SwiftOfficeCore.XMLElement("a:cs", [("typeface", "+mn-cs")])
                            ]
                        )
                    ]
                )
            )
        }
        return SwiftOfficeCore.XMLElement(tagName, [], elements: children)
    }
}
