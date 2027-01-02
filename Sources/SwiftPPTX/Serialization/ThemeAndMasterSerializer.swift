import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Shared DrawingML Primitives

enum DrawingMLXML {
    static func textElement(_ name: String, text: String) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(name, text: text)
    }

    static func color(_ slideColor: OfficeColor) -> SwiftOfficeCore.XMLElement {
        DrawingMLChartWriter.colorElement(slideColor)
    }

    static func fill(_ fillStyle: OfficeFillStyle) -> SwiftOfficeCore.XMLElement {
        switch fillStyle {
        case .none, .picture:
            return SwiftOfficeCore.XMLElement("a:noFill")
        case .solid(let c):
            return SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [color(c)])
        case .pattern(let name, let front, let back):
            return SwiftOfficeCore.XMLElement("a:pattFill", [("prst", name)], elements: [
                SwiftOfficeCore.XMLElement("a:fgClr", [], elements: [color(front)]),
                SwiftOfficeCore.XMLElement("a:bgClr", [], elements: [color(back)])
            ])
        case .linearGradient(let stops, let angleDegrees):
            return gradientFill(stops: stops, angleDegrees: angleDegrees)
        case .radialGradient(let stops, let centerX, let centerY):
            return radialGradientFill(stops: stops, centerX: centerX, centerY: centerY)
        case .pathGradient(let stops, let path, let centerX, let centerY):
            return radialGradientFill(stops: stops, path: path.rawValue, centerX: centerX, centerY: centerY)
        }
    }

    static func radialGradientFill(
        stops: [GradientStop],
        path: String = "circle",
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
        let l = clampedInt(centerX * 100_000.0, min: 0, max: 100_000)
        let t = clampedInt(centerY * 100_000.0, min: 0, max: 100_000)
        let r = 100_000 - l
        let b = 100_000 - t
        return SwiftOfficeCore.XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                SwiftOfficeCore.XMLElement("a:gsLst", [], elements: gsElements),
                SwiftOfficeCore.XMLElement("a:path", [("path", path)], elements: [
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
        let angle = RotationAngle.degrees(angleDegrees).units
        return SwiftOfficeCore.XMLElement(
            "a:gradFill",
            [("rotWithShape", "1")],
            elements: [
                SwiftOfficeCore.XMLElement("a:gsLst", [], elements: gsElements),
                SwiftOfficeCore.XMLElement("a:lin", [("ang", String(angle)), ("scaled", "1")])
            ]
        )
    }

    static func line(_ stroke: OfficeStrokeStyle, tagName: String = "a:ln") -> SwiftOfficeCore.XMLElement {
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

    static func outerShadow(_ shadow: OfficeShadowStyle) -> SwiftOfficeCore.XMLElement {
        let blur = max(0, shadow.blurRadius.emu)
        let dist = max(0, shadow.distance.emu)
        let dir = RotationAngle.degrees(shadow.angleDegrees).units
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

    // MARK: Theme (ppt/theme/theme1.xml and theme2.xml)

    static func buildThemeDocument(_ theme: Theme) -> SwiftOfficeCore.XMLDocument { ThemePart.document(theme) }
}

// MARK: - Notes Master and Package Property Parts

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
}

extension OPCPackage {
    func themeRoot(_ path: String, limits: SecurityLimits) throws(OfficeError) -> SwiftOfficeCore.XMLElement? {
        guard let root = try xmlPart(path, limits: limits)?.root, root.localName == "theme",
              let namespace = root[attribute: root.prefix.map { "xmlns:\($0)" } ?? "xmlns"],
              Self.transitionalAddress(namespace) == OPCNamespaces.drawingML else { return nil }
        return root
    }
}

extension PackageSerializer {
    func unusedPartPath(_ stem: String, startingAt number: Int = 1) -> String {
        var index = number
        while package.hasPart("\(stem)\(index).xml") { index += 1 }
        return "/\(stem)\(index).xml"
    }

    mutating func modelThemePath() throws(OfficeError) -> String {
        if let generatedThemePath { return generatedThemePath }
        let path = unusedPartPath("ppt/theme/theme")
        try package.setXMLPart(
            path, contentType: OPCContentTypes.theme, document: ThemeAndMasterSerializer.buildThemeDocument(presentation.theme)
        )
        generatedThemePath = path
        checkedThemes[path] = path
        return path
    }

    mutating func checkedThemePath(_ path: String) throws(OfficeError) -> String {
        if let checked = checkedThemes[path] { return checked }
        let checked = try isValidTheme(path) ? path : modelThemePath()
        checkedThemes[path] = checked
        return checked
    }

    private func isValidTheme(_ path: String) throws(OfficeError) -> Bool {
        guard package.contentType(forPart: path)?.caseInsensitiveCompare(OPCContentTypes.theme) == .orderedSame else { return false }
        let root: SwiftOfficeCore.XMLElement
        do {
            guard let parsed = try package.themeRoot(path, limits: options.limits) else { return false }
            root = parsed
        } catch {
            if case .limitExceeded = error { throw error }
            return false
        }
        return Self.hasBoundNamespaces(root, bound: ["xml"])
    }

    private static func hasBoundNamespaces(_ element: SwiftOfficeCore.XMLElement, bound: Set<String>) -> Bool {
        var scope = bound
        for attr in element.attributes where attr.name.hasPrefix("xmlns:") {
            let prefix = String(attr.name.dropFirst(6))
            if prefix.isEmpty || attr.value.isEmpty { return false }
            scope.insert(prefix)
        }
        if let prefix = element.prefix, !scope.contains(prefix) { return false }
        for attr in element.attributes where attr.name != "xmlns" && !attr.name.hasPrefix("xmlns:") {
            if let colon = attr.name.firstIndex(of: ":") {
                let prefix = String(attr.name[..<colon])
                if !scope.contains(prefix) { return false }
            }
        }
        for child in element.children {
            if case .element(let sub) = child, !hasBoundNamespaces(sub, bound: scope) { return false }
        }
        return true
    }
}
