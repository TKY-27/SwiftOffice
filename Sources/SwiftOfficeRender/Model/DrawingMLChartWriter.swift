import Foundation
import SwiftOfficeCore

package enum DrawingMLChartWriter {
    /// DrawingML keeps spaces as they are and does not allow `xml:space`.
    package static func textElement(_ name: String, text: String) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(name, text: text)
    }

    package static func colorElement(_ slideColor: OfficeColor) -> SwiftOfficeCore.XMLElement {
        switch slideColor {
        case .invalidHex(let value):
            return SwiftOfficeCore.XMLElement("a:srgbClr", [("val", value)])
        case .rgb(let r, let g, let b):
            return SwiftOfficeCore.XMLElement("a:srgbClr", [("val", String(format: "%02X%02X%02X", r, g, b))])
        case .scheme(let token):
            return SwiftOfficeCore.XMLElement("a:schemeClr", [("val", token.rawValue)])
        case .system(let name, let lastRGB):
            let validHex = OfficeColor.rgbDigits(lastRGB)?.uppercased() ?? lastRGB
            return SwiftOfficeCore.XMLElement("a:sysClr", [("val", name.isEmpty ? "windowText" : name), ("lastClr", validHex)])
        case .preset(let presetName):
            return SwiftOfficeCore.XMLElement("a:prstClr", [("val", presetName.isEmpty ? "black" : presetName)])
        case .modified(let base, let transforms):
            var element = colorElement(base)
            for transform in transforms {
                element.append(
                    SwiftOfficeCore.XMLElement(transform.ooxmlTagName, [("val", String(transform.ooxmlThousandthsValue))])
                )
            }
            return element
        }
    }

    static let categoryAxisID = "100001"
    static let valueAxisID = "100002"
    static let secondaryCategoryAxisID = "100003"
    static let secondaryValueAxisID = "100004"
    /// Series of a surface stand one behind the other on an axis of their own.
    static let seriesAxisID = "100005"
    static let accentCycle: [SchemeColor] = [
        .accent1, .accent2, .accent3, .accent4, .accent5, .accent6
    ]

    package static func excelColumnName(for zeroBasedIndex: Int) -> String {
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

    package static func buildChartDocument(
        for chart: OfficeChart,
        workbookRelId: String?,
        defaultLanguage: String = "en-US"
    ) -> SwiftOfficeCore.XMLDocument {
        let chart = chart.savable()
        let formatCode = chart.numberFormat.isEmpty ? "General" : chart.numberFormat

        var chartChildren: [SwiftOfficeCore.XMLElement] = []
        if let title = chart.title, !title.isEmpty {
            chartChildren.append(buildChartTitle(title, defaultLanguage: defaultLanguage, fontSizeHundredths: 1400))
            chartChildren.append(SwiftOfficeCore.XMLElement("c:autoTitleDeleted", [("val", "0")]))
        } else {
            chartChildren.append(SwiftOfficeCore.XMLElement("c:autoTitleDeleted", [("val", "1")]))
        }

        chartChildren.append(buildPlotArea(for: chart, formatCode: formatCode, defaultLanguage: defaultLanguage))

        if chart.legendPosition != .none {
            chartChildren.append(
                SwiftOfficeCore.XMLElement("c:legend", [], elements: [
                    SwiftOfficeCore.XMLElement("c:legendPos", [("val", chart.legendPosition.rawValue)]),
                    SwiftOfficeCore.XMLElement("c:overlay", [("val", "0")])
                ])
            )
        }

        chartChildren.append(SwiftOfficeCore.XMLElement("c:plotVisOnly", [("val", "1")]))
        chartChildren.append(SwiftOfficeCore.XMLElement("c:dispBlanksAs", [("val", chart.axes.blanks.rawValue)]))

        var chartSpaceChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("c:date1904", [("val", "0")]),
            SwiftOfficeCore.XMLElement("c:lang", [("val", defaultLanguage)]),
            SwiftOfficeCore.XMLElement("c:roundedCorners", [("val", "0")]),
            SwiftOfficeCore.XMLElement("c:chart", [], elements: chartChildren),
            SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:noFill"),
                SwiftOfficeCore.XMLElement("a:ln", [], elements: [SwiftOfficeCore.XMLElement("a:noFill")])
            ])
        ]
        if let workbookRelId {
            chartSpaceChildren.append(
                SwiftOfficeCore.XMLElement("c:externalData", [("r:id", workbookRelId)], elements: [
                    SwiftOfficeCore.XMLElement("c:autoUpdate", [("val", "0")])
                ])
            )
        }

        var root = SwiftOfficeCore.XMLElement(
            "c:chartSpace",
            [
                ("xmlns:c", OPCNamespaces.chartML),
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships)
            ],
            elements: chartSpaceChildren
        )
        // What Office reads differently in files of Office 2007 must not be missing.
        root.fillInOffice2007Chart()
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    // MARK: - Private Chart XML Builders

    static func buildChartTitle(
        _ title: String,
        defaultLanguage: String,
        fontSizeHundredths: Int
    ) -> SwiftOfficeCore.XMLElement {
        let titleColor = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
            SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")])
        ])
        let sz = String(fontSizeHundredths)
        let rich = SwiftOfficeCore.XMLElement("c:rich", [], elements: [
            SwiftOfficeCore.XMLElement("a:bodyPr"),
            SwiftOfficeCore.XMLElement("a:lstStyle"),
            SwiftOfficeCore.XMLElement("a:p", [], elements: [
                SwiftOfficeCore.XMLElement("a:pPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:defRPr", [("sz", sz), ("b", "1")], elements: [titleColor])
                ]),
                SwiftOfficeCore.XMLElement("a:r", [], elements: [
                    SwiftOfficeCore.XMLElement("a:rPr", [("lang", defaultLanguage), ("sz", sz), ("b", "1")], elements: [titleColor]),
                    textElement("a:t", text: title)
                ]),
                SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
            ])
        ])

        return SwiftOfficeCore.XMLElement("c:title", [], elements: [
            SwiftOfficeCore.XMLElement("c:tx", [], elements: [rich]),
            SwiftOfficeCore.XMLElement("c:overlay", [("val", "0")])
        ])
    }

    private static func buildPlotArea(
        for chart: OfficeChart,
        formatCode: String,
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLElement {
        let (_, colLayout) = DrawingMLChartWorkbookCodec.columnLayout(for: chart)
        let isPrimaryRadial = chart.kind == .pie || chart.kind == .doughnut
        let groups = chart.plotGroups()
        let primary = groups.first { !$0.usesSecondaryAxis }?.kind ?? chart.kind
        let secondary = groups.first { $0.usesSecondaryAxis }?.kind
        var plotChildren: [SwiftOfficeCore.XMLElement] = [SwiftOfficeCore.XMLElement("c:layout")]

        for group in groups {
            let catID = group.usesSecondaryAxis ? secondaryCategoryAxisID : categoryAxisID
            let valID = group.usesSecondaryAxis ? secondaryValueAxisID : valueAxisID
            let serEls = group.indices.map { index in
                buildSeries(
                    chart.series[index],
                    index: index,
                    effectiveKind: group.kind,
                    columns: colLayout[index],
                    chart: chart,
                    formatCode: formatCode
                )
            }
            let dLbls = buildDataLabels(
                showsValues: chart.showsDataLabels,
                showsPercent: chart.showsPercentDataLabels,
                kind: group.kind
            )
            plotChildren.append(buildChartTypeNode(
                kind: group.kind,
                seriesElements: serEls,
                dLbls: dLbls,
                catAxisID: catID,
                valAxisID: valID,
                holeSize: chart.look.holeSize
            ))
        }

        if !isPrimaryRadial {
            appendPlotAxes(
                to: &plotChildren,
                chart: chart,
                primary: primary,
                secondary: secondary,
                formatCode: formatCode,
                defaultLanguage: defaultLanguage
            )
        }
        return SwiftOfficeCore.XMLElement("c:plotArea", [], elements: plotChildren)
    }

    private static func appendPlotAxes(
        to plotChildren: inout [SwiftOfficeCore.XMLElement],
        chart: OfficeChart,
        primary: ChartKind,
        secondary: ChartKind?,
        formatCode: String,
        defaultLanguage: String
    ) {
        let horizontal = chart.usesHorizontalBars
        if primary.isXY {
            plotChildren.append(buildValueAxis(
                axisID: categoryAxisID, crossAxisID: valueAxisID, position: "b",
                crosses: chart.primaryAxisCrosses.rawValue, crossesAt: chart.primaryAxisCrossesAt,
                isArea: false, grid: chart.look.categoryGrid, formatCode: "General", scale: chart.xAxisScale,
                isReversed: chart.reversesCategories, labels: chart.axes.categoryLabels, ticks: chart.axes.categoryTicks,
                title: chart.categoryAxisTitle, defaultLanguage: defaultLanguage
            ))
        } else {
            plotChildren.append(buildCategoryAxis(
                axisID: categoryAxisID, crossAxisID: valueAxisID, isHorizontalBar: horizontal,
                isReversed: chart.reversesCategories, labels: chart.axes.categoryLabels, ticks: chart.axes.categoryTicks,
                grid: chart.look.categoryGrid,
                crosses: chart.primaryAxisCrosses.rawValue, crossesAt: chart.primaryAxisCrossesAt,
                title: chart.categoryAxisTitle, defaultLanguage: defaultLanguage
            ))
        }
        plotChildren.append(buildValueAxis(
            axisID: valueAxisID, crossAxisID: categoryAxisID, position: horizontal ? "b" : "l",
            crosses: chart.axes.valueAxisCrosses.rawValue, crossesAt: chart.axes.valueAxisCrossesAt,
            isArea: primary.isArea, grid: chart.look.valueGrid, formatCode: primary.isPercent ? "0%" : formatCode,
            scale: chart.valueAxisScale, isReversed: chart.axes.reversesValues, labels: chart.axes.valueLabels,
            ticks: chart.axes.valueTicks, title: chart.valueAxisTitle, defaultLanguage: defaultLanguage
        ))
        if chart.plotGroups().contains(where: { $0.kind == .surface }) {
            plotChildren.append(buildSeriesAxis(labels: chart.axes.categoryLabels))
        }

        guard let secondary else { return }
        if secondary.isXY {
            let x = chart.axes.secondaryX
            plotChildren.append(buildValueAxis(
                axisID: secondaryCategoryAxisID, crossAxisID: secondaryValueAxisID, position: horizontal ? "l" : "b",
                crosses: chart.secondaryAxisCrosses.rawValue, crossesAt: chart.secondaryAxisCrossesAt, isArea: false,
                grid: nil, formatCode: x?.format ?? "General",
                scale: x?.scale ?? (primary.isXY ? ChartAxisScale() : chart.xAxisScale),
                isReversed: x?.isReversed ?? chart.reversesCategories, labels: x?.labels ?? .deleted, ticks: .init(), title: nil,
                defaultLanguage: defaultLanguage
            ))
        } else {
            plotChildren.append(buildCategoryAxis(
                axisID: secondaryCategoryAxisID, crossAxisID: secondaryValueAxisID, isHorizontalBar: horizontal,
                isReversed: chart.reversesCategories, labels: .deleted, ticks: .init(), crosses: chart.secondaryAxisCrosses.rawValue,
                crossesAt: chart.secondaryAxisCrossesAt, title: nil, defaultLanguage: defaultLanguage
            ))
        }
        // The reader finds the property that 'crossesAt' overrides here.
        let crosses = chart.secondaryAxisCrossesAt != nil && chart.secondaryAxisCrosses != .autoZero
            ? chart.secondaryAxisCrosses.rawValue : "max"
        plotChildren.append(buildSecondaryValueAxis(
            chart, position: horizontal ? "t" : "r", crosses: crosses, defaultLanguage: defaultLanguage
        ))
    }

    private static func buildSeriesAxis(labels: ChartAxisLayout.Labels) -> SwiftOfficeCore.XMLElement {
        let values = [
            ("c:delete", labels == .deleted ? "1" : "0"), ("c:axPos", "b"), ("c:majorTickMark", "none"), ("c:minorTickMark", "none"),
            ("c:tickLblPos", (labels == .deleted ? .nextTo : labels).rawValue), ("c:crossAx", categoryAxisID), ("c:crosses", "autoZero")
        ]
        return SwiftOfficeCore.XMLElement("c:serAx", [], elements: [
            SwiftOfficeCore.XMLElement("c:axId", [("val", seriesAxisID)]), buildScaling(ChartAxisScale(), isReversed: false)
        ] + values.map { SwiftOfficeCore.XMLElement($0, [("val", $1)]) })
    }

    private static func buildSecondaryValueAxis(
        _ chart: OfficeChart, position: String, crosses: String, defaultLanguage: String
    ) -> SwiftOfficeCore.XMLElement {
        buildValueAxis(
            axisID: secondaryValueAxisID,
            crossAxisID: secondaryCategoryAxisID,
            position: position,
            crosses: crosses,
            crossesAt: nil,
            isArea: false,
            grid: nil,
            formatCode: "General",
            scale: chart.secondaryValueAxisScale,
            isReversed: chart.axes.reversesSecondaryValues,
            labels: chart.axes.secondaryValueLabels,
            ticks: chart.axes.secondaryValueTicks,
            title: chart.secondaryValueAxisTitle,
            defaultLanguage: defaultLanguage
        )
    }

}

// MARK: - Chart Type and Series Builders

extension DrawingMLChartWriter {
    static func buildChartTypeNode(
        kind: ChartKind,
        seriesElements: [SwiftOfficeCore.XMLElement],
        dLbls: SwiftOfficeCore.XMLElement,
        catAxisID: String,
        valAxisID: String,
        holeSize: Int
    ) -> SwiftOfficeCore.XMLElement {
        switch kind {
        case .columnClustered, .columnStacked, .columnPercentStacked,
             .barClustered, .barStacked, .barPercentStacked:
            let isBar = (kind == .barClustered || kind == .barStacked || kind == .barPercentStacked)
            let grouping: String = switch kind {
            case .columnPercentStacked, .barPercentStacked: "percentStacked"
            case .columnStacked, .barStacked: "stacked"
            default: "clustered"
            }
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:barDir", [("val", isBar ? "bar" : "col")]),
                SwiftOfficeCore.XMLElement("c:grouping", [("val", grouping)]),
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:gapWidth", [("val", "150")]))
            if grouping != "clustered" {
                children.append(SwiftOfficeCore.XMLElement("c:overlap", [("val", "100")]))
            }
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", catAxisID)]))
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", valAxisID)]))
            return SwiftOfficeCore.XMLElement("c:barChart", [], elements: children)

        case .line, .lineStacked, .linePercentStacked:
            let grouping: String = switch kind {
            case .linePercentStacked: "percentStacked"
            case .lineStacked: "stacked"
            default: "standard"
            }
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:grouping", [("val", grouping)]),
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:marker", [("val", "1")]))
            children.append(SwiftOfficeCore.XMLElement("c:smooth", [("val", "0")]))
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", catAxisID)]))
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", valAxisID)]))
            return SwiftOfficeCore.XMLElement("c:lineChart", [], elements: children)

        case .area, .areaStacked, .areaPercentStacked:
            let grouping: String = switch kind {
            case .areaPercentStacked: "percentStacked"
            case .areaStacked: "stacked"
            default: "standard"
            }
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:grouping", [("val", grouping)]),
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", catAxisID)]))
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", valAxisID)]))
            return SwiftOfficeCore.XMLElement("c:areaChart", [], elements: children)

        case .stock:
            let hasOpen = seriesElements.count > 3
            let bars = SwiftOfficeCore.XMLElement("c:upDownBars", [], elements: [
                SwiftOfficeCore.XMLElement("c:gapWidth", [("val", "150")]), buildStockBar("c:upBars", color: "bg1"),
                buildStockBar("c:downBars", color: "tx1")
            ])
            let children = seriesElements + [dLbls, SwiftOfficeCore.XMLElement("c:hiLowLines", [], elements: [
                SwiftOfficeCore.XMLElement("c:spPr", [], elements: [buildStockLine()])
            ])] + (hasOpen ? [bars] : []) + [catAxisID, valAxisID].map { SwiftOfficeCore.XMLElement("c:axId", [("val", $0)]) }
            return SwiftOfficeCore.XMLElement("c:stockChart", [], elements: children)

        case .surface:
            return SwiftOfficeCore.XMLElement(
                "c:surfaceChart", [], elements: [SwiftOfficeCore.XMLElement("c:wireframe", [("val", "0")])] + seriesElements
                    + [catAxisID, valAxisID, seriesAxisID].map { SwiftOfficeCore.XMLElement("c:axId", [("val", $0)]) }
            )

        default:
            return buildRadialOrXYChartTypeNode(
                kind: kind, seriesElements: seriesElements, dLbls: dLbls, catAxisID: catAxisID, valAxisID: valAxisID, holeSize: holeSize
            )
        }
    }

    private static func buildStockLine() -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("a:ln", [("w", "9525")], elements: [
            SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(.scheme(.text1))])
        ])
    }

    private static func buildStockBar(_ name: String, color: String) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(name, [], elements: [SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
            SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [SwiftOfficeCore.XMLElement("a:schemeClr", [("val", color)])]),
            buildStockLine()
        ])])
    }

    private static func buildRadialOrXYChartTypeNode(
        kind: ChartKind,
        seriesElements: [SwiftOfficeCore.XMLElement],
        dLbls: SwiftOfficeCore.XMLElement,
        catAxisID: String,
        valAxisID: String,
        holeSize: Int
    ) -> SwiftOfficeCore.XMLElement {
        switch kind {
        case .pie, .doughnut:
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "1")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:firstSliceAng", [("val", "0")]))
            if kind == .doughnut {
                children.append(SwiftOfficeCore.XMLElement("c:holeSize", [("val", String(holeSize))]))
                return SwiftOfficeCore.XMLElement("c:doughnutChart", [], elements: children)
            }
            return SwiftOfficeCore.XMLElement("c:pieChart", [], elements: children)

        case .scatter, .scatterLines:
            let scatterStyle = kind == .scatterLines ? "lineMarker" : "marker"
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:scatterStyle", [("val", scatterStyle)]),
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", catAxisID)]))
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", valAxisID)]))
            return SwiftOfficeCore.XMLElement("c:scatterChart", [], elements: children)

        case .bubble:
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:bubbleScale", [("val", "100")]))
            children.append(SwiftOfficeCore.XMLElement("c:showNegBubbles", [("val", "0")]))
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", catAxisID)]))
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", valAxisID)]))
            return SwiftOfficeCore.XMLElement("c:bubbleChart", [], elements: children)

        default:
            let radarStyle = kind == .radarFilled ? "filled" : "marker"
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:radarStyle", [("val", radarStyle)]),
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "0")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", catAxisID)]))
            children.append(SwiftOfficeCore.XMLElement("c:axId", [("val", valAxisID)]))
            return SwiftOfficeCore.XMLElement("c:radarChart", [], elements: children)
        }
    }

    static func buildSeries(
        _ series: ChartSeries,
        index: Int,
        effectiveKind: ChartKind,
        columns: ChartSeriesColumns,
        chart: OfficeChart,
        formatCode: String
    ) -> SwiftOfficeCore.XMLElement {
        let xColLetter = excelColumnName(for: columns.xColumn)
        let yColLetter = excelColumnName(for: columns.yColumn)
        var children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("c:idx", [("val", String(index))]),
            SwiftOfficeCore.XMLElement("c:order", [("val", String(index))]),
            SwiftOfficeCore.XMLElement("c:tx", [], elements: [
                SwiftOfficeCore.XMLElement("c:strRef", [], elements: [
                    SwiftOfficeCore.XMLElement("c:f", text: "Sheet1!$\(yColLetter)$1"),
                    SwiftOfficeCore.XMLElement("c:strCache", [], elements: [
                        SwiftOfficeCore.XMLElement("c:ptCount", [("val", "1")]),
                        SwiftOfficeCore.XMLElement("c:pt", [("idx", "0")], elements: [
                            textElement("c:v", text: series.name)
                        ])
                    ])
                ])
            ])
        ]

        let resolvedColor = series.color ?? .scheme(accentCycle[index % accentCycle.count])
        if effectiveKind == .stock {
            // The lines between the series show the values, and a dash the close where no bar ends at it.
            let group = chart.series.indices.filter {
                chart.effectiveKind(of: chart.series[$0]) == .stock && chart.series[$0].usesSecondaryAxis == series.usesSecondaryAxis
            }
            let hasDash = group.count == 3 && index == group.last
            children.append(SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:ln", [("w", "19050")], elements: [SwiftOfficeCore.XMLElement("a:noFill")])
            ]))
            children.append(SwiftOfficeCore.XMLElement("c:marker", [], elements: [
                SwiftOfficeCore.XMLElement("c:symbol", [("val", hasDash ? "dash" : "none")])
            ] + (hasDash ? [SwiftOfficeCore.XMLElement("c:size", [("val", "7")]), SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(.scheme(.text1))]),
                buildStockLine()
            ])] : [])))
        } else {
            appendSeriesStyle(to: &children, series: series, effectiveKind: effectiveKind, resolvedColor: resolvedColor)
        }
        appendSeriesData(
            to: &children, series: series, effectiveKind: effectiveKind,
            columns: columns, xColLetter: xColLetter, yColLetter: yColLetter,
            chart: chart, formatCode: formatCode
        )
        return SwiftOfficeCore.XMLElement("c:ser", [], elements: children)
    }

    private static func appendSeriesStyle(
        to children: inout [SwiftOfficeCore.XMLElement],
        series: ChartSeries,
        effectiveKind: ChartKind,
        resolvedColor: OfficeColor
    ) {
        switch effectiveKind {
        case .columnClustered, .columnStacked, .columnPercentStacked,
             .barClustered, .barStacked, .barPercentStacked:
            children.append(SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
            ]))
            children.append(SwiftOfficeCore.XMLElement("c:invertIfNegative", [("val", "0")]))

        case .area, .areaStacked, .areaPercentStacked, .radarFilled, .bubble:
            children.append(SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
            ]))
            if effectiveKind == .bubble {
                children.append(SwiftOfficeCore.XMLElement("c:invertIfNegative", [("val", "0")]))
            }

        case .stock, .surface:
            break

        case .line, .lineStacked, .linePercentStacked, .radar:
            children.append(SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:ln", [("w", "28575"), ("cap", "rnd")], elements: [
                    SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
                ])
            ]))
            children.append(SwiftOfficeCore.XMLElement("c:marker", [], elements: [
                SwiftOfficeCore.XMLElement("c:symbol", [("val", effectiveKind == .radar ? "circle" : "none")])
            ]))

        case .scatter, .scatterLines:
            let lnChildren: [SwiftOfficeCore.XMLElement] = (effectiveKind == .scatterLines)
                ? [SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])]
                : [SwiftOfficeCore.XMLElement("a:noFill")]
            let lnAttrs: [(String, String)] = (effectiveKind == .scatterLines) ? [("w", "25400"), ("cap", "rnd")] : []
            children.append(SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:ln", lnAttrs, elements: lnChildren)
            ]))
            children.append(SwiftOfficeCore.XMLElement("c:marker", [], elements: [
                SwiftOfficeCore.XMLElement("c:symbol", [("val", "circle")]),
                SwiftOfficeCore.XMLElement("c:size", [("val", "6")]),
                SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
                ])
            ]))

        case .pie, .doughnut:
            if let explicitColor = series.color {
                children.append(SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(explicitColor)])
                ]))
            }
            for index in series.values.indices where series.color == nil || series[pointColor: index] != nil {
                children.append(SwiftOfficeCore.XMLElement("c:dPt", [], elements: [
                    SwiftOfficeCore.XMLElement("c:idx", [("val", String(index))]),
                    SwiftOfficeCore.XMLElement("c:bubble3D", [("val", "0")]),
                    SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                        SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(series.sliceColor(at: index))])
                    ])
                ]))
            }
        }
    }

    private static func appendSeriesData(
        to children: inout [SwiftOfficeCore.XMLElement],
        series: ChartSeries,
        effectiveKind: ChartKind,
        columns: ChartSeriesColumns,
        xColLetter: String,
        yColLetter: String,
        chart: OfficeChart,
        formatCode: String
    ) {
        if effectiveKind.isXY {
            let count = series.values.count
            let xEndRow = max(2, count + 1)
            if columns.usesCategoryLabels {
                children.append(buildStringDataNode(tagName: "c:xVal", categories: chart.categories))
            } else {
                let xVals = series.values.indices.map { series.xValue(at: $0, categories: chart.categories) }
                children.append(buildNumericDataNode(
                    tagName: "c:xVal", formula: "Sheet1!$\(xColLetter)$2:$\(xColLetter)$\(xEndRow)",
                    values: xVals, formatCode: "General"
                ))
            }
            children.append(buildNumericDataNode(
                tagName: "c:yVal", formula: "Sheet1!$\(yColLetter)$2:$\(yColLetter)$\(xEndRow)",
                values: series.values, blanks: series.blankPoints, formatCode: formatCode
            ))
            if effectiveKind == .bubble {
                let bColLetter = excelColumnName(for: columns.bubbleColumn ?? (columns.yColumn + 1))
                let bVals: [Double] = (0..<count).map { idx in
                    if let bv = series.bubbleSizes, idx < bv.count { return bv[idx] }
                    return 1.0
                }
                children.append(buildNumericDataNode(
                    tagName: "c:bubbleSize", formula: "Sheet1!$\(bColLetter)$2:$\(bColLetter)$\(xEndRow)",
                    values: bVals, formatCode: "General"
                ))
                children.append(SwiftOfficeCore.XMLElement("c:bubble3D", [("val", "0")]))
            } else {
                children.append(SwiftOfficeCore.XMLElement("c:smooth", [("val", "0")]))
            }
        } else {
            if !chart.categories.isEmpty {
                children.append(buildStringDataNode(tagName: "c:cat", categories: chart.categories))
            }
            children.append(buildNumericDataNode(
                tagName: "c:val",
                formula: "Sheet1!$\(yColLetter)$2:$\(yColLetter)$\(max(2, series.values.count + 1))",
                values: series.values, blanks: series.blankPoints, formatCode: formatCode
            ))
            if [.line, .lineStacked, .linePercentStacked, .stock].contains(effectiveKind) {
                children.append(SwiftOfficeCore.XMLElement("c:smooth", [("val", "0")]))
            }
        }
    }

}

// MARK: - Data Cache and Axis XML Builders

extension DrawingMLChartWriter {
    static func buildStringDataNode(tagName: String, categories: [String]) -> SwiftOfficeCore.XMLElement {
        let catPoints = categories.enumerated().map { cIdx, cat in
            SwiftOfficeCore.XMLElement("c:pt", [("idx", String(cIdx))], elements: [textElement("c:v", text: cat)])
        }
        return SwiftOfficeCore.XMLElement(tagName, [], elements: [
            SwiftOfficeCore.XMLElement("c:strRef", [], elements: [
                SwiftOfficeCore.XMLElement("c:f", text: "Sheet1!$A$2:$A$\(categories.count + 1)"),
                SwiftOfficeCore.XMLElement("c:strCache", [], elements: [
                    SwiftOfficeCore.XMLElement("c:ptCount", [("val", String(categories.count))])
                ] + catPoints)
            ])
        ])
    }

    private static func buildNumericDataNode(
        tagName: String,
        formula: String,
        values: [Double],
        blanks: Set<Int> = [],
        formatCode: String
    ) -> SwiftOfficeCore.XMLElement {
        guard !values.isEmpty else {
            return SwiftOfficeCore.XMLElement(tagName, [], elements: [
                SwiftOfficeCore.XMLElement("c:numLit", [], elements: [
                    textElement("c:formatCode", text: formatCode),
                    SwiftOfficeCore.XMLElement("c:ptCount", [("val", "0")])
                ])
            ])
        }
        let numPoints = values.enumerated().filter { !blanks.contains($0.offset) }.map { vIdx, val in
            SwiftOfficeCore.XMLElement("c:pt", [("idx", String(vIdx))], elements: [
                SwiftOfficeCore.XMLElement("c:v", text: formatNumericValue(val))
            ])
        }
        return SwiftOfficeCore.XMLElement(tagName, [], elements: [
            SwiftOfficeCore.XMLElement("c:numRef", [], elements: [
                SwiftOfficeCore.XMLElement("c:f", text: formula),
                SwiftOfficeCore.XMLElement("c:numCache", [], elements: [
                    textElement("c:formatCode", text: formatCode),
                    SwiftOfficeCore.XMLElement("c:ptCount", [("val", String(values.count))])
                ] + numPoints)
            ])
        ])
    }

    static func buildDataLabels(
        showsValues: Bool,
        showsPercent: Bool,
        kind: ChartKind
    ) -> SwiftOfficeCore.XMLElement {
        let isBubble = kind == .bubble
        let isRadial = kind == .pie || kind == .doughnut
        let emitPct = isRadial && showsPercent
        let emitVal = showsValues && !isBubble && !emitPct
        return SwiftOfficeCore.XMLElement("c:dLbls", [], elements: [
            SwiftOfficeCore.XMLElement("c:showLegendKey", [("val", "0")]),
            SwiftOfficeCore.XMLElement("c:showVal", [("val", emitVal ? "1" : "0")]),
            SwiftOfficeCore.XMLElement("c:showCatName", [("val", "0")]),
            SwiftOfficeCore.XMLElement("c:showSerName", [("val", "0")]),
            SwiftOfficeCore.XMLElement("c:showPercent", [("val", emitPct ? "1" : "0")]),
            SwiftOfficeCore.XMLElement("c:showBubbleSize", [("val", showsValues && isBubble ? "1" : "0")])
        ])
    }

    private static func gridlines(_ grid: OfficeStrokeStyle) -> SwiftOfficeCore.XMLElement {
        let fill = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(grid.color)])
        let line = SwiftOfficeCore.XMLElement("a:ln", [("w", String(grid.width.emu))], elements: [fill])
        return SwiftOfficeCore.XMLElement("c:majorGridlines", [], elements: [
            SwiftOfficeCore.XMLElement("c:spPr", [], elements: [line])
        ])
    }

    static func buildCategoryAxis(
        axisID: String,
        crossAxisID: String,
        isHorizontalBar: Bool,
        isReversed: Bool,
        labels: ChartAxisLayout.Labels,
        ticks: ChartAxisLayout.TickMarks,
        grid: OfficeStrokeStyle? = nil,
        crosses: String,
        crossesAt: Double?,
        title: String?,
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLElement {
        let axisLineColor = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
            SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                SwiftOfficeCore.XMLElement("a:lumMod", [("val", "15000")]),
                SwiftOfficeCore.XMLElement("a:lumOff", [("val", "85000")])
            ])
        ])
        let crossEl = crossesAt.map { SwiftOfficeCore.XMLElement("c:crossesAt", [("val", formatNumericValue($0))]) }
            ?? SwiftOfficeCore.XMLElement("c:crosses", [("val", crosses)])

        var elements: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("c:axId", [("val", axisID)]),
            SwiftOfficeCore.XMLElement("c:scaling", [], elements: [
                SwiftOfficeCore.XMLElement("c:orientation", [("val", isReversed ? "maxMin" : "minMax")])
            ]),
            SwiftOfficeCore.XMLElement("c:delete", [("val", labels == .deleted ? "1" : "0")]),
            SwiftOfficeCore.XMLElement("c:axPos", [("val", isHorizontalBar ? "l" : "b")])
        ]
        if let grid { elements.append(gridlines(grid)) }
        if let title, !title.isEmpty {
            elements.append(buildChartTitle(title, defaultLanguage: defaultLanguage, fontSizeHundredths: 1000))
        }
        elements += [
            SwiftOfficeCore.XMLElement("c:numFmt", [("formatCode", "General"), ("sourceLinked", "1")]),
            SwiftOfficeCore.XMLElement("c:majorTickMark", [("val", ticks.major.rawValue)]),
            SwiftOfficeCore.XMLElement("c:minorTickMark", [("val", ticks.minor.rawValue)]),
            SwiftOfficeCore.XMLElement("c:tickLblPos", [("val", (labels == .deleted ? .nextTo : labels).rawValue)]),
            SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:noFill"),
                SwiftOfficeCore.XMLElement("a:ln", [("w", "9525")], elements: [axisLineColor])
            ]),
            SwiftOfficeCore.XMLElement("c:crossAx", [("val", crossAxisID)]),
            crossEl,
            SwiftOfficeCore.XMLElement("c:auto", [("val", "1")]),
            SwiftOfficeCore.XMLElement("c:lblAlgn", [("val", "ctr")]),
            SwiftOfficeCore.XMLElement("c:lblOffset", [("val", "100")]),
            SwiftOfficeCore.XMLElement("c:noMultiLvlLbl", [("val", "0")])
        ]
        return SwiftOfficeCore.XMLElement("c:catAx", [], elements: elements)
    }

    static func buildValueAxis(
        axisID: String,
        crossAxisID: String,
        position: String,
        crosses: String,
        crossesAt: Double?,
        isArea: Bool,
        grid: OfficeStrokeStyle?,
        formatCode: String,
        scale: ChartAxisScale,
        isReversed: Bool,
        labels: ChartAxisLayout.Labels,
        ticks: ChartAxisLayout.TickMarks,
        title: String?,
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLElement {
        let crossEl = crossesAt.map { SwiftOfficeCore.XMLElement("c:crossesAt", [("val", formatNumericValue($0))]) }
            ?? SwiftOfficeCore.XMLElement("c:crosses", [("val", crosses)])

        var elements: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("c:axId", [("val", axisID)]),
            buildScaling(scale, isReversed: isReversed),
            SwiftOfficeCore.XMLElement("c:delete", [("val", labels == .deleted ? "1" : "0")]),
            SwiftOfficeCore.XMLElement("c:axPos", [("val", position)])
        ]
        if let grid { elements.append(gridlines(grid)) }
        if let title, !title.isEmpty {
            elements.append(buildChartTitle(title, defaultLanguage: defaultLanguage, fontSizeHundredths: 1000))
        }
        elements += [
            // As in Office, numbers look like those in the cells unless the chart has a format of its own.
            SwiftOfficeCore.XMLElement(
                "c:numFmt", [("formatCode", formatCode), ("sourceLinked", formatCode == "General" ? "1" : "0")]
            ),
            SwiftOfficeCore.XMLElement("c:majorTickMark", [("val", ticks.major.rawValue)]),
            SwiftOfficeCore.XMLElement("c:minorTickMark", [("val", ticks.minor.rawValue)]),
            SwiftOfficeCore.XMLElement("c:tickLblPos", [("val", (labels == .deleted ? .nextTo : labels).rawValue)]),
            SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:noFill"),
                SwiftOfficeCore.XMLElement("a:ln", [], elements: [SwiftOfficeCore.XMLElement("a:noFill")])
            ]),
            SwiftOfficeCore.XMLElement("c:crossAx", [("val", crossAxisID)]),
            crossEl,
            SwiftOfficeCore.XMLElement("c:crossBetween", [("val", isArea ? "midCat" : "between")])
        ]
        if let unit = scale.checked.majorUnit {
            elements.append(SwiftOfficeCore.XMLElement("c:majorUnit", [("val", formatNumericValue(unit))]))
        }
        return SwiftOfficeCore.XMLElement("c:valAx", [], elements: elements)
    }

    /// The order of these elements is fixed.
    static func buildScaling(_ scale: ChartAxisScale, isReversed: Bool) -> SwiftOfficeCore.XMLElement {
        let scale = scale.checked
        func element(_ name: String, _ value: Double?) -> [SwiftOfficeCore.XMLElement] {
            value.map { [SwiftOfficeCore.XMLElement(name, [("val", formatNumericValue($0))])] } ?? []
        }
        return SwiftOfficeCore.XMLElement(
            "c:scaling", [], elements: element("c:logBase", scale.logarithmBase)
                + [SwiftOfficeCore.XMLElement("c:orientation", [("val", isReversed ? "maxMin" : "minMax")])]
                + element("c:max", scale.maximum) + element("c:min", scale.minimum)
        )
    }

    /// The value with the 15 digits that Excel keeps.
    static func rounded15(_ value: Double) -> Double {
        Double(String(format: "%.15g", value)) ?? value
    }

    static func formatNumericValue(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(.towardZero), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }
}
