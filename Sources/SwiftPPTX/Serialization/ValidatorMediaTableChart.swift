import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Media, Table, Chart, Hyperlink and WCAG Contrast Validation

extension PresentationValidator {
    func validateImageAsset(
        _ asset: ImageAsset,
        slideIndex: Int,
        elementName: String,
        into issues: inout [ValidationIssue]
    ) {
        do {
            let meta = try asset.metadata(limits: limits)
            if !meta.format.isNativelyEmbeddable {
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX_MEDIA_UNSUPPORTED",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "Image format \"\(meta.format.rawValue)\" is not natively embeddable in standard PowerPoint blips."
                    )
                )
            }
        } catch let error {
            switch error {
            case .limitExceeded(let detail):
                issues.append(
                    ValidationIssue(
                        severity: .error,
                        code: "PPTX_LIMIT_IMAGE_SIZE",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: detail
                    )
                )
            case .unsupportedPicture(let detail):
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX_MEDIA_UNSUPPORTED",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: detail
                    )
                )
            default:
                break
            }
        }
    }

    func validateTable(
        _ table: SlideTable,
        slideIndex: Int,
        elementName: String,
        allSlideIDs: Set<SlideID>,
        slideBaseBG: RGBColor?,
        into issues: inout [ValidationIssue]
    ) {
        if table.rows.count > 1 && !table.hasHeaderRow {
            issues.append(
                ValidationIssue(
                    severity: .warning,
                    code: "PPTX_A11Y_TABLE_NO_HEADER",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: "Multi-row table does not mark its first row as a header row."
                )
            )
        }

        validateTableCellsAndContrast(
            table, slideIndex: slideIndex, elementName: elementName,
            allSlideIDs: allSlideIDs, slideBaseBG: slideBaseBG, into: &issues
        )
        validateTableGridSpans(table, slideIndex: slideIndex, elementName: elementName, into: &issues)
    }

    private func validateTableCellsAndContrast(
        _ table: SlideTable,
        slideIndex: Int,
        elementName: String,
        allSlideIDs: Set<SlideID>,
        slideBaseBG: RGBColor?,
        into issues: inout [ValidationIssue]
    ) {
        for (rIdx, row) in table.rows.enumerated() {
            for (cIdx, cell) in row.cells.enumerated() {
                let cellLabel = "\(elementName) [r\(rIdx + 1)c\(cIdx + 1)]"
                validateTextBodyStringsAndLinks(
                    cell.text, slideIndex: slideIndex, elementName: cellLabel,
                    allSlideIDs: allSlideIDs, into: &issues
                )

                let resolvedCellFill: OfficeFillStyle
                if let explicitFill = cell.fill {
                    resolvedCellFill = explicitFill
                } else if rIdx == 0 && table.hasHeaderRow, let hFill = table.headerFill {
                    resolvedCellFill = .solid(hFill)
                } else if table.hasBandedRows && ((table.hasHeaderRow ? rIdx : rIdx + 1) % 2 == 1),
                          let bFill = table.bandedRowFill {
                    resolvedCellFill = .solid(bFill)
                } else {
                    resolvedCellFill = .none
                }

                let cellBG = resolveFillBackgroundRGB(resolvedCellFill, over: slideBaseBG)
                let fallbackFG: OfficeColor = (rIdx == 0 && table.hasHeaderRow)
                    ? (table.headerTextColor ?? .scheme(.text1))
                    : .scheme(.text1)

                validateContrast(
                    body: cell.text, backgroundRGB: cellBG, defaultForeground: fallbackFG,
                    defaultFontSize: 14.0, slideIndex: slideIndex, elementName: cellLabel, into: &issues
                )
            }
        }
    }

    private func validateTableGridSpans(
        _ table: SlideTable,
        slideIndex: Int,
        elementName: String,
        into issues: inout [ValidationIssue]
    ) {
        let rowCount = table.rows.count
        let colCount = table.columnWidths.count
        guard rowCount > 0, colCount > 0 else {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX_TABLE_GRID_INVALID",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: "Table must contain at least 1 row and 1 column."
                )
            )
            return
        }

        if let badColIdx = table.columnWidths.firstIndex(where: { $0 <= .zero }) {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX_TABLE_GRID_INVALID",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: "Table column \(badColIdx + 1) has non-positive width (\(table.columnWidths[badColIdx].emu) EMU)."
                )
            )
        }

        var occupied = Array(repeating: Array(repeating: false, count: colCount), count: rowCount)
        for r in 0..<rowCount {
            var c = 0
            for cell in table.rows[r].cells {
                while c < colCount && occupied[r][c] { c += 1 }
                let (cSpan, rSpan) = (cell.columnSpan, cell.rowSpan)
                if cSpan < 1 || rSpan < 1 || c >= colCount || cSpan > colCount - c || rSpan > rowCount - r {
                    let spanMsg = "Table cell span (\(cSpan)x\(rSpan)) at row \(r + 1),"
                        + " column \(c + 1) exceeds \(colCount)x\(rowCount) table grid bounds."
                    issues.append(
                        ValidationIssue(
                            severity: .error,
                            code: "PPTX_TABLE_GRID_INVALID",
                            slideIndex: slideIndex,
                            elementName: elementName,
                            message: spanMsg
                        )
                    )
                    return
                }
                for dr in 0..<rSpan {
                    for dc in 0..<cSpan {
                        if occupied[r + dr][c + dc] {
                            issues.append(
                                ValidationIssue(
                                    severity: .error,
                                    code: "PPTX_TABLE_GRID_INVALID",
                                    slideIndex: slideIndex,
                                    elementName: elementName,
                                    message: "Overlapping merged cell spans at row \(r + dr + 1), column \(c + dc + 1)."
                                )
                            )
                            return
                        }
                        occupied[r + dr][c + dc] = true
                    }
                }
                c += cSpan
            }

            if let missingCol = occupied[r].firstIndex(of: false) {
                issues.append(
                    ValidationIssue(
                        severity: .error,
                        code: "PPTX_TABLE_GRID_INVALID",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "Table row \(r + 1) does not cover column \(missingCol + 1) of \(colCount)."
                    )
                )
                return
            }
        }
    }

    /// Data that a chart shows and its workbook does not have.
    func checkWorkbook(of element: ChartElement, slideIndex: Int, elementName: String, into issues: inout [ValidationIssue]) {
        guard let reason = element.source?.workbookProblem(for: element.chart, limits: limits) else { return }
        issues.append(ValidationIssue(
            severity: .warning, code: "PPTX_CHART_WORKBOOK_NOT_UPDATED", slideIndex: slideIndex, elementName: elementName,
            message: ChartSource.warning(reason, program: "PowerPoint")
        ))
    }

    func validateChart(
        _ chart: OfficeChart,
        slideIndex: Int,
        elementName: String,
        into issues: inout [ValidationIssue]
    ) {
        checkXMLString(chart.title, slideIndex: slideIndex, elementName: elementName, context: "chart title", into: &issues)
        checkXMLString(
            chart.numberFormat, slideIndex: slideIndex, elementName: elementName,
            context: "chart number format", into: &issues
        )
        for cat in chart.categories {
            checkXMLString(cat, slideIndex: slideIndex, elementName: elementName, context: "chart category", into: &issues)
        }
        for ser in chart.series {
            checkXMLString(ser.name, slideIndex: slideIndex, elementName: elementName, context: "chart series name", into: &issues)
        }

        let isXY = chart.kind == .scatter || chart.kind == .scatterLines || chart.kind == .bubble
        let requiresCategories = !isXY
        if (requiresCategories && chart.categories.isEmpty)
            || chart.series.isEmpty
            || chart.series.contains(where: { $0.values.isEmpty }) {
            let suffix = requiresCategories ? " and non-empty categories" : ""
            issues.append(
                ValidationIssue(
                    severity: .warning,
                    code: "PPTX_CHART_EMPTY",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: "Chart has no usable series with data values\(suffix)."
                )
            )
        }

        for usesSecondaryAxis in [false, true] {
            let count = chart.series.count { ($0.seriesKind ?? chart.kind) == .stock && $0.usesSecondaryAxis == usesSecondaryAxis }
            guard count > 0, !(3...4).contains(count) else { continue }
            issues.append(ValidationIssue(
                severity: .warning, code: "PPTX_CHART_STOCK_SERIES", slideIndex: slideIndex, elementName: elementName,
                message: "A stock chart needs high, low and close, or open, high, low and close. This one has \(count) series "
                    + "and is saved as a line chart."
            ))
        }

        if !chart.categories.isEmpty {
            for (sIdx, ser) in chart.series.enumerated() where ser.values.count != chart.categories.count {
                let sLabel = ser.name.isEmpty ? "Series \(sIdx + 1)" : "\"\(ser.name)\""
                let catMsg = "Chart series \(sLabel) has \(ser.values.count) value(s),"
                    + " mismatching category count (\(chart.categories.count))."
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX_CHART_SERIES_LENGTH",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: catMsg
                    )
                )
            }
        }

        if isXY {
            for (sIdx, ser) in chart.series.enumerated() {
                let sLabel = ser.name.isEmpty ? "Series \(sIdx + 1)" : "\"\(ser.name)\""
                if let xv = ser.xValues, !xv.isEmpty, xv.count != ser.values.count {
                    let xMsg = "Chart series \(sLabel) has \(xv.count) X value(s),"
                        + " mismatching Y value count (\(ser.values.count))."
                    issues.append(
                        ValidationIssue(
                            severity: .warning,
                            code: "PPTX_CHART_SERIES_LENGTH",
                            slideIndex: slideIndex,
                            elementName: elementName,
                            message: xMsg
                        )
                    )
                }
                if chart.kind == .bubble, let bv = ser.bubbleSizes, !bv.isEmpty, bv.count != ser.values.count {
                    let bMsg = "Chart series \(sLabel) has \(bv.count) bubble size(s),"
                        + " mismatching Y value count (\(ser.values.count))."
                    issues.append(
                        ValidationIssue(
                            severity: .warning,
                            code: "PPTX_CHART_SERIES_LENGTH",
                            slideIndex: slideIndex,
                            elementName: elementName,
                            message: bMsg
                        )
                    )
                }
            }
        }
    }

    func validateTextOverflow(
        body: TextBody,
        frame: OfficeFrame,
        defaultFontSize: Double,
        slideIndex: Int,
        elementName: String,
        into issues: inout [ValidationIssue]
    ) {
        guard body.autofit == .none,
              frame.width > .zero,
              frame.height > .zero,
              !body.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let metrics = DefaultTextMeasurer.shared.measure(
            body, availableWidth: frame.width, defaultFontSize: defaultFontSize
        )
        if metrics.requiredHeight > frame.height + .pt(4) {
            let reqPt = Int(metrics.requiredHeight.points.rounded())
            let availPt = Int(frame.height.points.rounded())
            let scalePct = metrics.recommendedFontScalePercent
            let msg = "Estimated text height (~\(reqPt) pt) exceeds shape frame height (\(availPt) pt)"
                + " with autofit disabled (recommended font scale: \(scalePct)%)."
            issues.append(
                ValidationIssue(
                    severity: .warning,
                    code: "PPTX_TEXT_OVERFLOW",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: msg
                )
            )
        }
    }

    func validateTextBodyStringsAndLinks(
        _ body: TextBody,
        slideIndex: Int,
        elementName: String,
        allSlideIDs: Set<SlideID>,
        into issues: inout [ValidationIssue]
    ) {
        for para in body.paragraphs {
            for run in para.runs {
                switch run.content {
                case .text(let s):
                    checkXMLString(s, slideIndex: slideIndex, elementName: elementName, context: "text run", into: &issues)
                case .field(_, _, let display):
                    checkXMLString(display, slideIndex: slideIndex, elementName: elementName, context: "text field", into: &issues)
                case .lineBreak:
                    break
                }
                validateHyperlink(
                    run.hyperlink, slideIndex: slideIndex, elementName: elementName,
                    allSlideIDs: allSlideIDs, into: &issues
                )
            }
        }
    }

    func checkXMLString(
        _ value: String?,
        slideIndex: Int?,
        elementName: String?,
        context: String,
        into issues: inout [ValidationIssue]
    ) {
        guard let value, !value.isEmpty else { return }
        if let bad = XMLWriter.containsInvalidXMLCharacters(value) {
            let hex = String(format: "U+%04X", bad.value)
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX_XML_INVALID_CHAR",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: "Illegal XML 1.0 character \(hex) in \(context)."
                )
            )
        }
    }

    func validateHyperlink(
        _ link: OfficeHyperlink?,
        slideIndex: Int,
        elementName: String,
        allSlideIDs: Set<SlideID>,
        into issues: inout [ValidationIssue]
    ) {
        guard let link else { return }
        switch link {
        case .slide(let targetID, let tooltip):
            checkXMLString(tooltip, slideIndex: slideIndex, elementName: elementName, context: "hyperlink tooltip", into: &issues)
            if !allSlideIDs.contains(targetID) {
                issues.append(
                    ValidationIssue(
                        severity: .error,
                        code: "PPTX_LINK_UNRESOLVED_SLIDE",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "Internal hyperlink references missing slide ID \"\(targetID.rawValue)\"."
                    )
                )
            }

        case .url(let rawURL, let tooltip):
            checkXMLString(tooltip, slideIndex: slideIndex, elementName: elementName, context: "hyperlink tooltip", into: &issues)
            if LinkSafety.isUnsafe(rawURL) {
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX_UNSAFE_HYPERLINK",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "The link '\(rawURL)' can run a program or open a file."
                    )
                )
            }

        case .nextSlide(let tooltip),
             .previousSlide(let tooltip),
             .firstSlide(let tooltip),
             .lastSlide(let tooltip):
            checkXMLString(tooltip, slideIndex: slideIndex, elementName: elementName, context: "hyperlink tooltip", into: &issues)
        }
    }

    func resolveSlideBackgroundRGB(_ slide: Slide) -> RGBColor? {
        let slideTheme = presentation.effectiveTheme(for: slide)
        guard let bg = slide.background else {
            return slideTheme.resolveColor(.scheme(.background1))
        }
        switch bg {
        case .solid(let color):
            guard let c = slideTheme.resolveColor(color) else { return nil }
            if c.alpha < 1.0, let master = slideTheme.resolveColor(.scheme(.background1)) {
                return c.composited(over: master)
            }
            return c
        case .linearGradient, .radialGradient, .rectangularGradient, .picture:
            return nil
        }
    }

    func resolveFillBackgroundRGB(_ fill: OfficeFillStyle, over slideBG: RGBColor?) -> RGBColor? {
        switch fill {
        case .none:
            return slideBG
        case .solid(let color):
            guard let c = presentation.theme.resolveColor(color) else { return nil }
            if c.alpha < 1.0 {
                guard let slideBG else { return c.alpha >= 0.99 ? c : nil }
                return c.composited(over: slideBG)
            }
            return c
        case .linearGradient, .radialGradient, .pathGradient, .picture, .pattern:
            return nil
        }
    }

    func validateContrast(
        body: TextBody,
        backgroundRGB: RGBColor?,
        defaultForeground: OfficeColor,
        defaultFontSize: Double,
        slideIndex: Int,
        elementName: String,
        into issues: inout [ValidationIssue]
    ) {
        struct ReportedKey: Hashable {
            let fgHex: String
            let bgHex: String
            let isLarge: Bool
        }
        var reported: Set<ReportedKey> = []

        for para in body.paragraphs {
            for run in para.runs {
                let text = run.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { continue }

                let effectiveBG: RGBColor?
                if let highlightColor = run.style.highlightColor, let hlRGB = presentation.theme.resolveColor(highlightColor) {
                    if hlRGB.alpha < 1.0, let backgroundRGB {
                        effectiveBG = hlRGB.composited(over: backgroundRGB)
                    } else {
                        effectiveBG = hlRGB
                    }
                } else {
                    effectiveBG = backgroundRGB
                }

                guard let bg = effectiveBG else { continue }
                let fgSlideColor = run.style.color ?? defaultForeground
                guard let rawFG = presentation.theme.resolveColor(fgSlideColor) else { continue }
                let fg = rawFG.alpha < 1.0 ? rawFG.composited(over: bg) : rawFG

                let size = run.style.fontSize ?? defaultFontSize
                let isBold = run.style.isBold == true
                let isLarge = size >= 18.0 || (size >= 14.0 && isBold)
                let required = isLarge ? 3.0 : 4.5

                let ratio = fg.contrastRatio(against: bg)
                if ratio < required {
                    let key = ReportedKey(fgHex: fg.hexDescription, bgHex: bg.hexDescription, isLarge: isLarge)
                    if reported.insert(key).inserted {
                        let ratioStr = String(format: "%.2f", ratio)
                        let reqStr = String(format: "%.1f", required)
                        let msg = "Text color \(fg.hexDescription) on \(bg.hexDescription) has contrast ratio \(ratioStr):1,"
                            + " below WCAG 2.1 AA minimum \(reqStr):1."
                        issues.append(
                            ValidationIssue(
                                severity: .warning,
                                code: "PPTX_A11Y_LOW_CONTRAST",
                                slideIndex: slideIndex,
                                elementName: elementName,
                                message: msg
                            )
                        )
                    }
                }
            }
        }
    }
}
