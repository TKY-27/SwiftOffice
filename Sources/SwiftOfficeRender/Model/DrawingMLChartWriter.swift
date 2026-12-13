import Foundation
import SwiftOfficeCore

package enum DrawingMLChartWriter {
    package static func needsSpacePreserve(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if let first = text.first, first.isWhitespace { return true }
        if let last = text.last, last.isWhitespace { return true }
        return text.contains("  ") || text.contains("\t") || text.contains("\n") || text.contains("\r")
    }

    package static func textElement(_ name: String, text: String) -> SwiftOfficeCore.XMLElement {
        var attrs: [(String, String)] = []
        if needsSpacePreserve(text) {
            attrs.append(("xml:space", "preserve"))
        }
        return SwiftOfficeCore.XMLElement(name, attrs, text: text)
    }

    package static func colorElement(_ slideColor: SlideColor) -> SwiftOfficeCore.XMLElement {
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
            var element = colorElement(base)
            for transform in transforms {
                element.append(
                    SwiftOfficeCore.XMLElement(transform.ooxmlTagName, [("val", String(transform.ooxmlThousandthsValue))])
                )
            }
            return element
        }
    }

    private static let categoryAxisID = "100001"
    private static let valueAxisID = "100002"
    private static let secondaryCategoryAxisID = "100003"
    private static let secondaryValueAxisID = "100004"
    private static let accentCycle: [SchemeColor] = [
        .accent1, .accent2, .accent3, .accent4, .accent5, .accent6
    ]

    /// Converts a zero-based column index into an Excel column identifier (0 -> "A", 1 -> "B", 26 -> "AA").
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
        for chart: SlideChart,
        workbookRelId: String?,
        defaultLanguage: String = "en-US"
    ) -> SwiftOfficeCore.XMLDocument {
        let formatCode = chart.numberFormat.isEmpty ? "General" : chart.numberFormat

        var chartChildren: [SwiftOfficeCore.XMLElement] = []
        if let title = chart.title {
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
        chartChildren.append(SwiftOfficeCore.XMLElement("c:dispBlanksAs", [("val", "gap")]))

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

        let root = SwiftOfficeCore.XMLElement(
            "c:chartSpace",
            [
                ("xmlns:c", OPCNamespaces.chartML),
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships)
            ],
            elements: chartSpaceChildren
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    // MARK: - Private Chart XML Builders

    private static func buildChartTitle(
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

    private struct PlotGroup {
        let kind: ChartKind
        let usesSecondaryAxis: Bool
        var series: [(index: Int, series: ChartSeries)]
    }

    private static func buildPlotArea(
        for chart: SlideChart,
        formatCode: String,
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLElement {
        let (_, colLayout) = DrawingMLChartWorkbookCodec.columnLayout(for: chart)
        let isPrimaryRadial = chart.kind == .pie || chart.kind == .doughnut
        let isPrimaryXY = chart.kind == .scatter || chart.kind == .scatterLines || chart.kind == .bubble

        var groups: [PlotGroup] = []
        if chart.series.isEmpty {
            groups.append(PlotGroup(kind: chart.kind, usesSecondaryAxis: false, series: []))
        } else {
            for (idx, ser) in chart.series.enumerated() {
                let effectiveKind = (isPrimaryRadial || isPrimaryXY) ? chart.kind : (ser.seriesKind ?? chart.kind)
                let secondary = (!isPrimaryRadial && !isPrimaryXY) ? ser.usesSecondaryAxis : false
                if let gIdx = groups.firstIndex(where: { $0.kind == effectiveKind && $0.usesSecondaryAxis == secondary }) {
                    groups[gIdx].series.append((idx, ser))
                } else {
                    groups.append(PlotGroup(kind: effectiveKind, usesSecondaryAxis: secondary, series: [(idx, ser)]))
                }
            }
        }

        let hasSecondaryAxis = groups.contains(where: \.usesSecondaryAxis)
        var plotChildren: [SwiftOfficeCore.XMLElement] = [SwiftOfficeCore.XMLElement("c:layout")]

        for group in groups {
            let catID = group.usesSecondaryAxis ? secondaryCategoryAxisID : categoryAxisID
            let valID = group.usesSecondaryAxis ? secondaryValueAxisID : valueAxisID
            let serEls = group.series.map { pair in
                buildSeries(
                    pair.series,
                    index: pair.index,
                    effectiveKind: group.kind,
                    columns: colLayout[pair.index],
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
                valAxisID: valID
            ))
        }

        if isPrimaryRadial {
            return SwiftOfficeCore.XMLElement("c:plotArea", [], elements: plotChildren)
        }

        if isPrimaryXY {
            plotChildren.append(buildValueAxis(
                axisID: categoryAxisID,
                crossAxisID: valueAxisID,
                position: "b",
                crosses: "autoZero",
                isArea: false,
                showGridlines: false,
                formatCode: "General",
                title: chart.categoryAxisTitle,
                defaultLanguage: defaultLanguage
            ))
            plotChildren.append(buildValueAxis(
                axisID: valueAxisID,
                crossAxisID: categoryAxisID,
                position: "l",
                crosses: "autoZero",
                isArea: false,
                showGridlines: true,
                formatCode: formatCode,
                title: chart.valueAxisTitle,
                defaultLanguage: defaultLanguage
            ))
            return SwiftOfficeCore.XMLElement("c:plotArea", [], elements: plotChildren)
        }

        let isHorizontalBar = (chart.kind == .barClustered || chart.kind == .barStacked || chart.kind == .barPercentStacked)
        let isArea = (chart.kind == .area || chart.kind == .areaStacked || chart.kind == .areaPercentStacked)
        let isPercent = (chart.kind == .columnPercentStacked || chart.kind == .barPercentStacked
                         || chart.kind == .linePercentStacked || chart.kind == .areaPercentStacked)
        let valFormat = isPercent ? "0%" : formatCode

        plotChildren.append(buildCategoryAxis(
            axisID: categoryAxisID,
            crossAxisID: valueAxisID,
            isHorizontalBar: isHorizontalBar,
            deleted: false,
            title: chart.categoryAxisTitle,
            defaultLanguage: defaultLanguage
        ))
        plotChildren.append(buildValueAxis(
            axisID: valueAxisID,
            crossAxisID: categoryAxisID,
            position: isHorizontalBar ? "b" : "l",
            crosses: "autoZero",
            isArea: isArea,
            showGridlines: true,
            formatCode: valFormat,
            title: chart.valueAxisTitle,
            defaultLanguage: defaultLanguage
        ))

        if hasSecondaryAxis {
            plotChildren.append(buildCategoryAxis(
                axisID: secondaryCategoryAxisID,
                crossAxisID: secondaryValueAxisID,
                isHorizontalBar: isHorizontalBar,
                deleted: true,
                title: nil,
                defaultLanguage: defaultLanguage
            ))
            plotChildren.append(buildValueAxis(
                axisID: secondaryValueAxisID,
                crossAxisID: secondaryCategoryAxisID,
                position: isHorizontalBar ? "t" : "r",
                crosses: "max",
                isArea: false,
                showGridlines: false,
                formatCode: "General",
                title: chart.secondaryValueAxisTitle,
                defaultLanguage: defaultLanguage
            ))
        }

        return SwiftOfficeCore.XMLElement("c:plotArea", [], elements: plotChildren)
    }

    private static func buildChartTypeNode(
        kind: ChartKind,
        seriesElements: [SwiftOfficeCore.XMLElement],
        dLbls: SwiftOfficeCore.XMLElement,
        catAxisID: String,
        valAxisID: String
    ) -> SwiftOfficeCore.XMLElement {
        switch kind {
        case .columnClustered, .columnStacked, .columnPercentStacked,
             .barClustered, .barStacked, .barPercentStacked:
            let isBar = (kind == .barClustered || kind == .barStacked || kind == .barPercentStacked)
            let grouping: String
            switch kind {
            case .columnPercentStacked, .barPercentStacked: grouping = "percentStacked"
            case .columnStacked, .barStacked: grouping = "stacked"
            default: grouping = "clustered"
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
            let grouping: String
            switch kind {
            case .linePercentStacked: grouping = "percentStacked"
            case .lineStacked: grouping = "stacked"
            default: grouping = "standard"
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
            let grouping: String
            switch kind {
            case .areaPercentStacked: grouping = "percentStacked"
            case .areaStacked: grouping = "stacked"
            default: grouping = "standard"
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

        case .pie:
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "1")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:firstSliceAng", [("val", "0")]))
            return SwiftOfficeCore.XMLElement("c:pieChart", [], elements: children)

        case .doughnut:
            var children: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("c:varyColors", [("val", "1")])
            ]
            children.append(contentsOf: seriesElements)
            children.append(dLbls)
            children.append(SwiftOfficeCore.XMLElement("c:firstSliceAng", [("val", "0")]))
            children.append(SwiftOfficeCore.XMLElement("c:holeSize", [("val", "55")]))
            return SwiftOfficeCore.XMLElement("c:doughnutChart", [], elements: children)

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

        case .radar, .radarFilled:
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

    private static func buildSeries(
        _ series: ChartSeries,
        index: Int,
        effectiveKind: ChartKind,
        columns: ChartSeriesColumns,
        chart: SlideChart,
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

        let fallbackScheme = accentCycle[index % accentCycle.count]
        let resolvedColor = series.color ?? .scheme(fallbackScheme)

        switch effectiveKind {
        case .columnClustered, .columnStacked, .columnPercentStacked,
             .barClustered, .barStacked, .barPercentStacked:
            children.append(
                SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
                ])
            )
            children.append(SwiftOfficeCore.XMLElement("c:invertIfNegative", [("val", "0")]))

        case .area, .areaStacked, .areaPercentStacked, .radarFilled, .bubble:
            children.append(
                SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
                ])
            )
            if effectiveKind == .bubble {
                children.append(SwiftOfficeCore.XMLElement("c:invertIfNegative", [("val", "0")]))
            }

        case .line, .lineStacked, .linePercentStacked, .radar:
            children.append(
                SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:ln", [("w", "28575"), ("cap", "rnd")], elements: [
                        SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
                    ])
                ])
            )
            children.append(
                SwiftOfficeCore.XMLElement("c:marker", [], elements: [
                    SwiftOfficeCore.XMLElement("c:symbol", [("val", effectiveKind == .radar ? "circle" : "none")])
                ])
            )

        case .scatter, .scatterLines:
            if effectiveKind == .scatterLines {
                children.append(
                    SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                        SwiftOfficeCore.XMLElement("a:ln", [("w", "25400"), ("cap", "rnd")], elements: [
                            SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
                        ])
                    ])
                )
            } else {
                children.append(
                    SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                        SwiftOfficeCore.XMLElement("a:ln", [], elements: [SwiftOfficeCore.XMLElement("a:noFill")])
                    ])
                )
            }
            children.append(
                SwiftOfficeCore.XMLElement("c:marker", [], elements: [
                    SwiftOfficeCore.XMLElement("c:symbol", [("val", "circle")]),
                    SwiftOfficeCore.XMLElement("c:size", [("val", "6")]),
                    SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                        SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(resolvedColor)])
                    ])
                ])
            )

        case .pie, .doughnut:
            if let explicitColor = series.color {
                children.append(
                    SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                        SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [colorElement(explicitColor)])
                    ])
                )
            } else {
                for ptIdx in 0..<series.values.count {
                    let sliceScheme = accentCycle[ptIdx % accentCycle.count]
                    children.append(
                        SwiftOfficeCore.XMLElement("c:dPt", [], elements: [
                            SwiftOfficeCore.XMLElement("c:idx", [("val", String(ptIdx))]),
                            SwiftOfficeCore.XMLElement("c:bubble3D", [("val", "0")]),
                            SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                                SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
                                    SwiftOfficeCore.XMLElement("a:schemeClr", [("val", sliceScheme.rawValue)])
                                ])
                            ])
                        ])
                    )
                }
            }
        }

        let isXY = effectiveKind == .scatter || effectiveKind == .scatterLines || effectiveKind == .bubble
        if isXY {
            let count = series.values.count
            let xEndRow = max(2, count + 1)
            if let xv = series.xValues, !xv.isEmpty {
                let xVals: [Double] = (0..<count).map { idx in idx < xv.count ? xv[idx] : Double(idx + 1) }
                children.append(buildNumericDataNode(
                    tagName: "c:xVal",
                    formula: "Sheet1!$\(xColLetter)$2:$\(xColLetter)$\(xEndRow)",
                    values: xVals,
                    formatCode: "General"
                ))
            } else if !chart.categories.isEmpty {
                let catPoints = chart.categories.enumerated().map { cIdx, cat in
                    SwiftOfficeCore.XMLElement("c:pt", [("idx", String(cIdx))], elements: [
                        textElement("c:v", text: cat)
                    ])
                }
                children.append(
                    SwiftOfficeCore.XMLElement("c:xVal", [], elements: [
                        SwiftOfficeCore.XMLElement("c:strRef", [], elements: [
                            SwiftOfficeCore.XMLElement("c:f", text: "Sheet1!$A$2:$A$\(chart.categories.count + 1)"),
                            SwiftOfficeCore.XMLElement("c:strCache", [], elements: [
                                SwiftOfficeCore.XMLElement("c:ptCount", [("val", String(chart.categories.count))])
                            ] + catPoints)
                        ])
                    ])
                )
            } else {
                let xVals = (0..<count).map { Double($0 + 1) }
                children.append(buildNumericDataNode(
                    tagName: "c:xVal",
                    formula: "Sheet1!$\(xColLetter)$2:$\(xColLetter)$\(xEndRow)",
                    values: xVals,
                    formatCode: "General"
                ))
            }
            children.append(buildNumericDataNode(
                tagName: "c:yVal",
                formula: "Sheet1!$\(yColLetter)$2:$\(yColLetter)$\(xEndRow)",
                values: series.values,
                formatCode: formatCode
            ))
            if effectiveKind == .bubble {
                let bColLetter = excelColumnName(for: columns.bubbleColumn ?? (columns.yColumn + 1))
                let bVals: [Double] = (0..<count).map { idx in
                    if let bv = series.bubbleSizes, idx < bv.count { return bv[idx] }
                    return 1.0
                }
                children.append(buildNumericDataNode(
                    tagName: "c:bubbleSize",
                    formula: "Sheet1!$\(bColLetter)$2:$\(bColLetter)$\(xEndRow)",
                    values: bVals,
                    formatCode: "General"
                ))
                children.append(SwiftOfficeCore.XMLElement("c:bubble3D", [("val", "0")]))
            }
            if effectiveKind == .scatter || effectiveKind == .scatterLines {
                children.append(SwiftOfficeCore.XMLElement("c:smooth", [("val", "0")]))
            }
        } else {
            if !chart.categories.isEmpty {
                let catPoints = chart.categories.enumerated().map { cIdx, cat in
                    SwiftOfficeCore.XMLElement("c:pt", [("idx", String(cIdx))], elements: [
                        textElement("c:v", text: cat)
                    ])
                }
                children.append(
                    SwiftOfficeCore.XMLElement("c:cat", [], elements: [
                        SwiftOfficeCore.XMLElement("c:strRef", [], elements: [
                            SwiftOfficeCore.XMLElement("c:f", text: "Sheet1!$A$2:$A$\(chart.categories.count + 1)"),
                            SwiftOfficeCore.XMLElement("c:strCache", [], elements: [
                                SwiftOfficeCore.XMLElement("c:ptCount", [("val", String(chart.categories.count))])
                            ] + catPoints)
                        ])
                    ])
                )
            }
            children.append(buildNumericDataNode(
                tagName: "c:val",
                formula: "Sheet1!$\(yColLetter)$2:$\(yColLetter)$\(max(2, series.values.count + 1))",
                values: series.values,
                formatCode: formatCode
            ))
            if effectiveKind == .line || effectiveKind == .lineStacked || effectiveKind == .linePercentStacked {
                children.append(SwiftOfficeCore.XMLElement("c:smooth", [("val", "0")]))
            }
        }

        return SwiftOfficeCore.XMLElement("c:ser", [], elements: children)
    }

    private static func buildNumericDataNode(
        tagName: String,
        formula: String,
        values: [Double],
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
        let numPoints = values.enumerated().map { vIdx, val in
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

    private static func buildDataLabels(
        showsValues: Bool,
        showsPercent: Bool,
        kind: ChartKind
    ) -> SwiftOfficeCore.XMLElement {
        let isBubble = kind == .bubble
        let isRadial = kind == .pie || kind == .doughnut
        let emitPct = showsValues && isRadial && showsPercent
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

    private static func buildCategoryAxis(
        axisID: String,
        crossAxisID: String,
        isHorizontalBar: Bool,
        deleted: Bool,
        title: String?,
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLElement {
        let axisLineColor = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
            SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                SwiftOfficeCore.XMLElement("a:lumMod", [("val", "15000")]),
                SwiftOfficeCore.XMLElement("a:lumOff", [("val", "85000")])
            ])
        ])

        var elements: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("c:axId", [("val", axisID)]),
            SwiftOfficeCore.XMLElement("c:scaling", [], elements: [
                SwiftOfficeCore.XMLElement("c:orientation", [("val", "minMax")])
            ]),
            SwiftOfficeCore.XMLElement("c:delete", [("val", deleted ? "1" : "0")]),
            SwiftOfficeCore.XMLElement("c:axPos", [("val", isHorizontalBar ? "l" : "b")])
        ]
        if let title, !title.isEmpty {
            elements.append(buildChartTitle(title, defaultLanguage: defaultLanguage, fontSizeHundredths: 1000))
        }
        elements += [
            SwiftOfficeCore.XMLElement("c:numFmt", [("formatCode", "General"), ("sourceLinked", "1")]),
            SwiftOfficeCore.XMLElement("c:majorTickMark", [("val", "none")]),
            SwiftOfficeCore.XMLElement("c:minorTickMark", [("val", "none")]),
            SwiftOfficeCore.XMLElement("c:tickLblPos", [("val", "nextTo")]),
            SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:noFill"),
                SwiftOfficeCore.XMLElement("a:ln", [("w", "9525")], elements: [axisLineColor])
            ]),
            SwiftOfficeCore.XMLElement("c:crossAx", [("val", crossAxisID)]),
            SwiftOfficeCore.XMLElement("c:crosses", [("val", "autoZero")]),
            SwiftOfficeCore.XMLElement("c:auto", [("val", "1")]),
            SwiftOfficeCore.XMLElement("c:lblAlgn", [("val", "ctr")]),
            SwiftOfficeCore.XMLElement("c:lblOffset", [("val", "100")]),
            SwiftOfficeCore.XMLElement("c:noMultiLvlLbl", [("val", "0")])
        ]
        return SwiftOfficeCore.XMLElement("c:catAx", [], elements: elements)
    }

    private static func buildValueAxis(
        axisID: String,
        crossAxisID: String,
        position: String,
        crosses: String,
        isArea: Bool,
        showGridlines: Bool,
        formatCode: String,
        title: String?,
        defaultLanguage: String
    ) -> SwiftOfficeCore.XMLElement {
        let gridlineColor = SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [
            SwiftOfficeCore.XMLElement("a:schemeClr", [("val", "tx1")], elements: [
                SwiftOfficeCore.XMLElement("a:lumMod", [("val", "15000")]),
                SwiftOfficeCore.XMLElement("a:lumOff", [("val", "85000")])
            ])
        ])

        var elements: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("c:axId", [("val", axisID)]),
            SwiftOfficeCore.XMLElement("c:scaling", [], elements: [
                SwiftOfficeCore.XMLElement("c:orientation", [("val", "minMax")])
            ]),
            SwiftOfficeCore.XMLElement("c:delete", [("val", "0")]),
            SwiftOfficeCore.XMLElement("c:axPos", [("val", position)])
        ]
        if showGridlines {
            elements.append(
                SwiftOfficeCore.XMLElement("c:majorGridlines", [], elements: [
                    SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                        SwiftOfficeCore.XMLElement("a:ln", [("w", "9525")], elements: [gridlineColor])
                    ])
                ])
            )
        }
        if let title, !title.isEmpty {
            elements.append(buildChartTitle(title, defaultLanguage: defaultLanguage, fontSizeHundredths: 1000))
        }
        elements += [
            SwiftOfficeCore.XMLElement("c:numFmt", [("formatCode", formatCode), ("sourceLinked", "0")]),
            SwiftOfficeCore.XMLElement("c:majorTickMark", [("val", "none")]),
            SwiftOfficeCore.XMLElement("c:minorTickMark", [("val", "none")]),
            SwiftOfficeCore.XMLElement("c:tickLblPos", [("val", "nextTo")]),
            SwiftOfficeCore.XMLElement("c:spPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:noFill"),
                SwiftOfficeCore.XMLElement("a:ln", [], elements: [SwiftOfficeCore.XMLElement("a:noFill")])
            ]),
            SwiftOfficeCore.XMLElement("c:crossAx", [("val", crossAxisID)]),
            SwiftOfficeCore.XMLElement("c:crosses", [("val", crosses)]),
            SwiftOfficeCore.XMLElement("c:crossBetween", [("val", isArea ? "midCat" : "between")])
        ]
        return SwiftOfficeCore.XMLElement("c:valAx", [], elements: elements)
    }

    private static func formatNumericValue(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(.towardZero), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }
}
