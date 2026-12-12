import Foundation

enum ChartSerializer {
    private static let categoryAxisID = "100001"
    private static let valueAxisID = "100002"
    private static let accentCycle: [SchemeColor] = [
        .accent1, .accent2, .accent3, .accent4, .accent5, .accent6
    ]

    /// Converts a zero-based column index into an Excel column identifier (0 -> "A", 1 -> "B", 26 -> "AA").
    static func excelColumnName(for zeroBasedIndex: Int) -> String {
        var number = max(0, zeroBasedIndex) + 1
        var characters: [Character] = []
        while number > 0 {
            let remainder = (number - 1) % 26
            if let scalar = UnicodeScalar(65 + remainder) {
                characters.append(Character(scalar))
            }
            number = (number - 1) / 26
        }
        return String(characters.reversed())
    }

    static func buildChartDocument(
        for chart: SlideChart,
        workbookRelId: String,
        defaultLanguage: String = "en-US"
    ) -> XMLDocument {
        let formatCode = chart.numberFormat.isEmpty ? "General" : chart.numberFormat

        var chartChildren: [XMLElement] = []
        if let title = chart.title {
            chartChildren.append(buildChartTitle(title, defaultLanguage: defaultLanguage))
            chartChildren.append(XMLElement("c:autoTitleDeleted", [("val", "0")]))
        } else {
            chartChildren.append(XMLElement("c:autoTitleDeleted", [("val", "1")]))
        }

        chartChildren.append(buildPlotArea(for: chart, formatCode: formatCode))

        if chart.legendPosition != .none {
            chartChildren.append(
                XMLElement("c:legend", [], elements: [
                    XMLElement("c:legendPos", [("val", chart.legendPosition.rawValue)]),
                    XMLElement("c:overlay", [("val", "0")])
                ])
            )
        }

        chartChildren.append(XMLElement("c:plotVisOnly", [("val", "1")]))
        chartChildren.append(XMLElement("c:dispBlanksAs", [("val", "gap")]))

        let chartSpaceChildren: [XMLElement] = [
            XMLElement("c:date1904", [("val", "0")]),
            XMLElement("c:lang", [("val", defaultLanguage)]),
            XMLElement("c:roundedCorners", [("val", "0")]),
            XMLElement("c:chart", [], elements: chartChildren),
            XMLElement("c:spPr", [], elements: [
                XMLElement("a:noFill"),
                XMLElement("a:ln", [], elements: [XMLElement("a:noFill")])
            ]),
            XMLElement("c:externalData", [("r:id", workbookRelId)], elements: [
                XMLElement("c:autoUpdate", [("val", "0")])
            ])
        ]

        let root = XMLElement(
            "c:chartSpace",
            [
                ("xmlns:c", OPCNamespaces.chartML),
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships)
            ],
            elements: chartSpaceChildren
        )
        return XMLDocument(root: root)
    }

    static func buildEmbeddedWorkbook(
        for chart: SlideChart,
        deterministicTimestamps: Bool = true,
        limits: SecurityLimits = .standard
    ) throws(PPTXError) -> Data {
        let spreadsheetNS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"

        let contentTypesDoc = XMLDocument(
            root: XMLElement(
                "Types",
                [("xmlns", OPCNamespaces.contentTypes)],
                elements: [
                    XMLElement("Default", [
                        ("Extension", "rels"),
                        ("ContentType", OPCContentTypes.relationships)
                    ]),
                    XMLElement("Default", [
                        ("Extension", "xml"),
                        ("ContentType", "application/xml")
                    ]),
                    XMLElement("Override", [
                        ("PartName", "/xl/workbook.xml"),
                        ("ContentType", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml")
                    ]),
                    XMLElement("Override", [
                        ("PartName", "/xl/worksheets/sheet1.xml"),
                        ("ContentType", "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml")
                    ]),
                    XMLElement("Override", [
                        ("PartName", "/xl/styles.xml"),
                        ("ContentType", "application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml")
                    ])
                ]
            )
        )

        let rootRelsDoc = XMLDocument(
            root: XMLElement(
                "Relationships",
                [("xmlns", OPCNamespaces.packageRelationships)],
                elements: [
                    XMLElement("Relationship", [
                        ("Id", "rId1"),
                        ("Type", OPCRelationshipTypes.officeDocument),
                        ("Target", "xl/workbook.xml")
                    ])
                ]
            )
        )

        let workbookDoc = XMLDocument(
            root: XMLElement(
                "workbook",
                [
                    ("xmlns", spreadsheetNS),
                    ("xmlns:r", OPCNamespaces.relationships)
                ],
                elements: [
                    XMLElement("sheets", [], elements: [
                        XMLElement("sheet", [
                            ("name", "Sheet1"),
                            ("sheetId", "1"),
                            ("r:id", "rId1")
                        ])
                    ])
                ]
            )
        )

        let workbookRelsDoc = XMLDocument(
            root: XMLElement(
                "Relationships",
                [("xmlns", OPCNamespaces.packageRelationships)],
                elements: [
                    XMLElement("Relationship", [
                        ("Id", "rId1"),
                        ("Type", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet"),
                        ("Target", "worksheets/sheet1.xml")
                    ]),
                    XMLElement("Relationship", [
                        ("Id", "rId2"),
                        ("Type", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles"),
                        ("Target", "styles.xml")
                    ])
                ]
            )
        )

        let stylesDoc = XMLDocument(
            root: XMLElement(
                "styleSheet",
                [("xmlns", spreadsheetNS)],
                elements: [
                    XMLElement("fonts", [("count", "1")], elements: [
                        XMLElement("font", [], elements: [
                            XMLElement("sz", [("val", "11")]),
                            XMLElement("name", [("val", "Calibri")])
                        ])
                    ]),
                    XMLElement("fills", [("count", "2")], elements: [
                        XMLElement("fill", [], elements: [
                            XMLElement("patternFill", [("patternType", "none")])
                        ]),
                        XMLElement("fill", [], elements: [
                            XMLElement("patternFill", [("patternType", "gray125")])
                        ])
                    ]),
                    XMLElement("borders", [("count", "1")], elements: [
                        XMLElement("border", [], elements: [
                            XMLElement("left"),
                            XMLElement("right"),
                            XMLElement("top"),
                            XMLElement("bottom"),
                            XMLElement("diagonal")
                        ])
                    ]),
                    XMLElement("cellStyleXfs", [("count", "1")], elements: [
                        XMLElement("xf", [("numFmtId", "0"), ("fontId", "0"), ("fillId", "0"), ("borderId", "0")])
                    ]),
                    XMLElement("cellXfs", [("count", "1")], elements: [
                        XMLElement("xf", [("numFmtId", "0"), ("fontId", "0"), ("fillId", "0"), ("borderId", "0"), ("xfId", "0")])
                    ])
                ]
            )
        )

        let sheetDoc = buildWorksheetDocument(for: chart, namespace: spreadsheetNS)

        let entries: [ZIPEntry] = [
            ZIPEntry(path: "[Content_Types].xml", data: try XMLWriter.serialize(contentTypesDoc)),
            ZIPEntry(path: "_rels/.rels", data: try XMLWriter.serialize(rootRelsDoc)),
            ZIPEntry(path: "xl/workbook.xml", data: try XMLWriter.serialize(workbookDoc)),
            ZIPEntry(path: "xl/_rels/workbook.xml.rels", data: try XMLWriter.serialize(workbookRelsDoc)),
            ZIPEntry(path: "xl/styles.xml", data: try XMLWriter.serialize(stylesDoc)),
            ZIPEntry(path: "xl/worksheets/sheet1.xml", data: try XMLWriter.serialize(sheetDoc))
        ]

        let archive = ZIPArchive(entries: entries)
        return try archive.serialize(deterministicTimestamps: deterministicTimestamps, limits: limits)
    }

    // MARK: - Private Chart XML Builders

    private static func buildChartTitle(_ title: String, defaultLanguage: String) -> XMLElement {
        let titleColor = XMLElement("a:solidFill", [], elements: [
            XMLElement("a:schemeClr", [("val", "tx1")])
        ])
        let rich = XMLElement("c:rich", [], elements: [
            XMLElement("a:bodyPr"),
            XMLElement("a:lstStyle"),
            XMLElement("a:p", [], elements: [
                XMLElement("a:pPr", [], elements: [
                    XMLElement("a:defRPr", [("sz", "1400"), ("b", "1")], elements: [titleColor])
                ]),
                XMLElement("a:r", [], elements: [
                    XMLElement("a:rPr", [("lang", defaultLanguage), ("sz", "1400"), ("b", "1")], elements: [titleColor]),
                    DrawingMLXML.textElement("a:t", text: title)
                ]),
                XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        ])

        return XMLElement("c:title", [], elements: [
            XMLElement("c:tx", [], elements: [rich]),
            XMLElement("c:overlay", [("val", "0")])
        ])
    }

    private static func buildPlotArea(for chart: SlideChart, formatCode: String) -> XMLElement {
        let dLbls = buildDataLabels(showsValues: chart.showsDataLabels)
        let seriesElements = chart.series.enumerated().map { idx, ser in
            buildSeries(ser, index: idx, chart: chart, formatCode: formatCode)
        }

        let chartElement: XMLElement
        let usesAxes: Bool

        switch chart.kind {
        case .columnClustered, .columnStacked, .barClustered, .barStacked:
            usesAxes = true
            let isBar = (chart.kind == .barClustered || chart.kind == .barStacked)
            let isStacked = (chart.kind == .columnStacked || chart.kind == .barStacked)
            var children: [XMLElement] = [
                XMLElement("c:barDir", [("val", isBar ? "bar" : "col")]),
                XMLElement("c:grouping", [("val", isStacked ? "stacked" : "clustered")]),
                XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(XMLElement("c:gapWidth", [("val", "150")]))
            if isStacked {
                children.append(XMLElement("c:overlap", [("val", "100")]))
            }
            children.append(XMLElement("c:axId", [("val", categoryAxisID)]))
            children.append(XMLElement("c:axId", [("val", valueAxisID)]))
            chartElement = XMLElement("c:barChart", [], elements: children)

        case .line:
            usesAxes = true
            var children: [XMLElement] = [
                XMLElement("c:grouping", [("val", "standard")]),
                XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(XMLElement("c:marker", [("val", "1")]))
            children.append(XMLElement("c:smooth", [("val", "0")]))
            children.append(XMLElement("c:axId", [("val", categoryAxisID)]))
            children.append(XMLElement("c:axId", [("val", valueAxisID)]))
            chartElement = XMLElement("c:lineChart", [], elements: children)

        case .area:
            usesAxes = true
            var children: [XMLElement] = [
                XMLElement("c:grouping", [("val", "standard")]),
                XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(XMLElement("c:axId", [("val", categoryAxisID)]))
            children.append(XMLElement("c:axId", [("val", valueAxisID)]))
            chartElement = XMLElement("c:areaChart", [], elements: children)

        case .pie:
            usesAxes = false
            var children: [XMLElement] = [
                XMLElement("c:varyColors", [("val", "1")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(XMLElement("c:firstSliceAng", [("val", "0")]))
            chartElement = XMLElement("c:pieChart", [], elements: children)

        case .doughnut:
            usesAxes = false
            var children: [XMLElement] = [
                XMLElement("c:varyColors", [("val", "1")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(XMLElement("c:firstSliceAng", [("val", "0")]))
            children.append(XMLElement("c:holeSize", [("val", "55")]))
            chartElement = XMLElement("c:doughnutChart", [], elements: children)
        }

        var plotChildren: [XMLElement] = [
            XMLElement("c:layout"),
            chartElement
        ]

        if usesAxes {
            let isHorizontalBar = (chart.kind == .barClustered || chart.kind == .barStacked)
            plotChildren.append(buildCategoryAxis(isHorizontalBar: isHorizontalBar))
            plotChildren.append(buildValueAxis(isHorizontalBar: isHorizontalBar, isArea: chart.kind == .area, formatCode: formatCode))
        }

        return XMLElement("c:plotArea", [], elements: plotChildren)
    }

    private static func buildSeries(
        _ series: ChartSeries,
        index: Int,
        chart: SlideChart,
        formatCode: String
    ) -> XMLElement {
        let colLetter = excelColumnName(for: index + 1)

        var children: [XMLElement] = [
            XMLElement("c:idx", [("val", String(index))]),
            XMLElement("c:order", [("val", String(index))]),
            XMLElement("c:tx", [], elements: [
                XMLElement("c:strRef", [], elements: [
                    XMLElement("c:f", text: "Sheet1!$\(colLetter)$1"),
                    XMLElement("c:strCache", [], elements: [
                        XMLElement("c:ptCount", [("val", "1")]),
                        XMLElement("c:pt", [("idx", "0")], elements: [
                            DrawingMLXML.textElement("c:v", text: series.name)
                        ])
                    ])
                ])
            ])
        ]

        let fallbackScheme = accentCycle[index % accentCycle.count]
        switch chart.kind {
        case .columnClustered, .columnStacked, .barClustered, .barStacked:
            let resolvedColor = series.color ?? .scheme(fallbackScheme)
            children.append(
                XMLElement("c:spPr", [], elements: [
                    XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(resolvedColor)])
                ])
            )
            children.append(XMLElement("c:invertIfNegative", [("val", "0")]))

        case .area:
            let resolvedColor = series.color ?? .scheme(fallbackScheme)
            children.append(
                XMLElement("c:spPr", [], elements: [
                    XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(resolvedColor)])
                ])
            )

        case .line:
            let resolvedColor = series.color ?? .scheme(fallbackScheme)
            children.append(
                XMLElement("c:spPr", [], elements: [
                    XMLElement("a:ln", [("w", "28575"), ("cap", "rnd")], elements: [
                        XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(resolvedColor)])
                    ])
                ])
            )
            children.append(
                XMLElement("c:marker", [], elements: [
                    XMLElement("c:symbol", [("val", "none")])
                ])
            )

        case .pie, .doughnut:
            if let explicitColor = series.color {
                children.append(
                    XMLElement("c:spPr", [], elements: [
                        XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(explicitColor)])
                    ])
                )
            } else {
                for ptIdx in 0..<series.values.count {
                    let sliceScheme = accentCycle[ptIdx % accentCycle.count]
                    children.append(
                        XMLElement("c:dPt", [], elements: [
                            XMLElement("c:idx", [("val", String(ptIdx))]),
                            XMLElement("c:bubble3D", [("val", "0")]),
                            XMLElement("c:spPr", [], elements: [
                                XMLElement("a:solidFill", [], elements: [
                                    XMLElement("a:schemeClr", [("val", sliceScheme.rawValue)])
                                ])
                            ])
                        ])
                    )
                }
            }
        }

        if !chart.categories.isEmpty {
            let catPoints = chart.categories.enumerated().map { cIdx, cat in
                XMLElement("c:pt", [("idx", String(cIdx))], elements: [
                    DrawingMLXML.textElement("c:v", text: cat)
                ])
            }
            children.append(
                XMLElement("c:cat", [], elements: [
                    XMLElement("c:strRef", [], elements: [
                        XMLElement("c:f", text: "Sheet1!$A$2:$A$\(chart.categories.count + 1)"),
                        XMLElement("c:strCache", [], elements: [
                            XMLElement("c:ptCount", [("val", String(chart.categories.count))])
                        ] + catPoints)
                    ])
                ])
            )
        }

        if !series.values.isEmpty {
            let numPoints = series.values.enumerated().map { vIdx, val in
                XMLElement("c:pt", [("idx", String(vIdx))], elements: [
                    XMLElement("c:v", text: formatNumericValue(val))
                ])
            }
            children.append(
                XMLElement("c:val", [], elements: [
                    XMLElement("c:numRef", [], elements: [
                        XMLElement("c:f", text: "Sheet1!$\(colLetter)$2:$\(colLetter)$\(series.values.count + 1)"),
                        XMLElement("c:numCache", [], elements: [
                            DrawingMLXML.textElement("c:formatCode", text: formatCode),
                            XMLElement("c:ptCount", [("val", String(series.values.count))])
                        ] + numPoints)
                    ])
                ])
            )
        } else {
            children.append(
                XMLElement("c:val", [], elements: [
                    XMLElement("c:numLit", [], elements: [
                        DrawingMLXML.textElement("c:formatCode", text: formatCode),
                        XMLElement("c:ptCount", [("val", "0")])
                    ])
                ])
            )
        }

        if chart.kind == .line {
            children.append(XMLElement("c:smooth", [("val", "0")]))
        }

        return XMLElement("c:ser", [], elements: children)
    }

    private static func buildDataLabels(showsValues: Bool) -> XMLElement {
        XMLElement("c:dLbls", [], elements: [
            XMLElement("c:showLegendKey", [("val", "0")]),
            XMLElement("c:showVal", [("val", showsValues ? "1" : "0")]),
            XMLElement("c:showCatName", [("val", "0")]),
            XMLElement("c:showSerName", [("val", "0")]),
            XMLElement("c:showPercent", [("val", "0")]),
            XMLElement("c:showBubbleSize", [("val", "0")])
        ])
    }

    private static func buildCategoryAxis(isHorizontalBar: Bool) -> XMLElement {
        let axisLineColor = XMLElement("a:solidFill", [], elements: [
            XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                XMLElement("a:lumMod", [("val", "15000")]),
                XMLElement("a:lumOff", [("val", "85000")])
            ])
        ])

        return XMLElement("c:catAx", [], elements: [
            XMLElement("c:axId", [("val", categoryAxisID)]),
            XMLElement("c:scaling", [], elements: [
                XMLElement("c:orientation", [("val", "minMax")])
            ]),
            XMLElement("c:delete", [("val", "0")]),
            XMLElement("c:axPos", [("val", isHorizontalBar ? "l" : "b")]),
            XMLElement("c:numFmt", [("formatCode", "General"), ("sourceLinked", "1")]),
            XMLElement("c:majorTickMark", [("val", "none")]),
            XMLElement("c:minorTickMark", [("val", "none")]),
            XMLElement("c:tickLblPos", [("val", "nextTo")]),
            XMLElement("c:spPr", [], elements: [
                XMLElement("a:noFill"),
                XMLElement("a:ln", [("w", "9525")], elements: [axisLineColor])
            ]),
            XMLElement("c:crossAx", [("val", valueAxisID)]),
            XMLElement("c:crosses", [("val", "autoZero")]),
            XMLElement("c:auto", [("val", "1")]),
            XMLElement("c:lblAlgn", [("val", "ctr")]),
            XMLElement("c:lblOffset", [("val", "100")]),
            XMLElement("c:noMultiLvlLbl", [("val", "0")])
        ])
    }

    private static func buildValueAxis(isHorizontalBar: Bool, isArea: Bool, formatCode: String) -> XMLElement {
        let gridlineColor = XMLElement("a:solidFill", [], elements: [
            XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                XMLElement("a:lumMod", [("val", "15000")]),
                XMLElement("a:lumOff", [("val", "85000")])
            ])
        ])

        return XMLElement("c:valAx", [], elements: [
            XMLElement("c:axId", [("val", valueAxisID)]),
            XMLElement("c:scaling", [], elements: [
                XMLElement("c:orientation", [("val", "minMax")])
            ]),
            XMLElement("c:delete", [("val", "0")]),
            XMLElement("c:axPos", [("val", isHorizontalBar ? "b" : "l")]),
            XMLElement("c:majorGridlines", [], elements: [
                XMLElement("c:spPr", [], elements: [
                    XMLElement("a:ln", [("w", "9525")], elements: [gridlineColor])
                ])
            ]),
            XMLElement("c:numFmt", [("formatCode", formatCode), ("sourceLinked", "0")]),
            XMLElement("c:majorTickMark", [("val", "none")]),
            XMLElement("c:minorTickMark", [("val", "none")]),
            XMLElement("c:tickLblPos", [("val", "nextTo")]),
            XMLElement("c:spPr", [], elements: [
                XMLElement("a:noFill"),
                XMLElement("a:ln", [], elements: [XMLElement("a:noFill")])
            ]),
            XMLElement("c:crossAx", [("val", categoryAxisID)]),
            XMLElement("c:crosses", [("val", "autoZero")]),
            XMLElement("c:crossBetween", [("val", isArea ? "midCat" : "between")])
        ])
    }

    private static func buildWorksheetDocument(for chart: SlideChart, namespace: String) -> XMLDocument {
        func inlineStringCell(ref: String, value: String) -> XMLElement {
            XMLElement("c", [("r", ref), ("t", "inlineStr")], elements: [
                XMLElement("is", [], elements: [
                    DrawingMLXML.textElement("t", text: value)
                ])
            ])
        }

        var headerCells: [XMLElement] = [inlineStringCell(ref: "A1", value: "")]
        for (sIdx, series) in chart.series.enumerated() {
            let col = excelColumnName(for: sIdx + 1)
            headerCells.append(inlineStringCell(ref: "\(col)1", value: series.name))
        }

        var rows: [XMLElement] = [
            XMLElement("row", [("r", "1")], elements: headerCells)
        ]

        let maxDataRows = max(chart.categories.count, chart.series.map(\.values.count).max() ?? 0)
        for rowOffset in 0..<maxDataRows {
            let excelRow = rowOffset + 2
            var rowCells: [XMLElement] = []
            let catText = rowOffset < chart.categories.count ? chart.categories[rowOffset] : ""
            rowCells.append(inlineStringCell(ref: "A\(excelRow)", value: catText))

            for (sIdx, series) in chart.series.enumerated() where rowOffset < series.values.count {
                let col = excelColumnName(for: sIdx + 1)
                rowCells.append(
                    XMLElement("c", [("r", "\(col)\(excelRow)")], elements: [
                        XMLElement("v", text: formatNumericValue(series.values[rowOffset]))
                    ])
                )
            }
            rows.append(XMLElement("row", [("r", String(excelRow))], elements: rowCells))
        }

        let root = XMLElement(
            "worksheet",
            [("xmlns", namespace)],
            elements: [XMLElement("sheetData", [], elements: rows)]
        )
        return XMLDocument(root: root)
    }

    private static func formatNumericValue(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(.towardZero), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }
}
