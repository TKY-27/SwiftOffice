import Foundation

extension Presentation {
    public func validate(limits: SecurityLimits = .standard) -> ValidationReport {
        PresentationValidator(presentation: self, limits: limits).validate()
    }
}

private struct PresentationValidator {
    static let minSlideAxisEMU: Int64 = 914_400
    static let maxSlideAxisEMU: Int64 = 51_206_400
    static let allowedURLSchemes: Set<String> = ["http", "https", "mailto", "file"]

    let presentation: Presentation
    let limits: SecurityLimits

    func validate() -> ValidationReport {
        var issues: [ValidationIssue] = []

        validateSlideSize(into: &issues)
        validateDocumentProperties(into: &issues)

        if presentation.slides.count > limits.maxSlideCount {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX-LIMIT-SLIDE-COUNT",
                    message: "Presentation contains \(presentation.slides.count) slides, exceeding the limit of \(limits.maxSlideCount)."
                )
            )
        }

        var allSlideIDs: Set<SlideID> = []
        var seenSlideIDs: Set<SlideID> = []
        for (idx, slide) in presentation.slides.enumerated() {
            allSlideIDs.insert(slide.id)
            if !seenSlideIDs.insert(slide.id).inserted {
                issues.append(
                    ValidationIssue(
                        severity: .error,
                        code: "PPTX-MODEL-DUPLICATE-SLIDE-ID",
                        slideIndex: idx,
                        message: "Duplicate slide ID \"\(slide.id.rawValue)\"."
                    )
                )
            }
        }

        for section in presentation.sections {
            checkXMLString(
                section.name,
                slideIndex: nil,
                elementName: "Section \"\(section.name)\"",
                context: "section name",
                into: &issues
            )
        }

        for (slideIdx, slide) in presentation.slides.enumerated() {
            validateSlide(slide, at: slideIdx, allSlideIDs: allSlideIDs, into: &issues)
        }

        return ValidationReport(issues: issues)
    }

    // MARK: - Presentation-Level Checks

    private func validateSlideSize(into issues: inout [ValidationIssue]) {
        let w = presentation.slideSize.width.emu
        let h = presentation.slideSize.height.emu
        if w < Self.minSlideAxisEMU || w > Self.maxSlideAxisEMU
            || h < Self.minSlideAxisEMU || h > Self.maxSlideAxisEMU {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX-MODEL-SLIDE-SIZE",
                    message: "Slide size (\(w) x \(h) EMU) is outside ECMA-376 bounds (\(Self.minSlideAxisEMU)...\(Self.maxSlideAxisEMU) EMU)."
                )
            )
        }
    }

    private func validateDocumentProperties(into issues: inout [ValidationIssue]) {
        let p = presentation.properties
        checkXMLString(p.title, slideIndex: nil, elementName: nil, context: "document title", into: &issues)
        checkXMLString(p.subject, slideIndex: nil, elementName: nil, context: "document subject", into: &issues)
        checkXMLString(p.author, slideIndex: nil, elementName: nil, context: "document author", into: &issues)
        checkXMLString(p.lastModifiedBy, slideIndex: nil, elementName: nil, context: "document lastModifiedBy", into: &issues)
        checkXMLString(p.description, slideIndex: nil, elementName: nil, context: "document description", into: &issues)
        checkXMLString(p.category, slideIndex: nil, elementName: nil, context: "document category", into: &issues)
        checkXMLString(p.company, slideIndex: nil, elementName: nil, context: "document company", into: &issues)
        for kw in p.keywords {
            checkXMLString(kw, slideIndex: nil, elementName: nil, context: "document keyword", into: &issues)
        }
    }

    // MARK: - Slide-Level Checks

    private func validateSlide(
        _ slide: Slide,
        at slideIdx: Int,
        allSlideIDs: Set<SlideID>,
        into issues: inout [ValidationIssue]
    ) {
        checkXMLString(slide.title, slideIndex: slideIdx, elementName: "Slide Title", context: "slide title", into: &issues)
        checkXMLString(slide.subtitle, slideIndex: slideIdx, elementName: "Slide Subtitle", context: "slide subtitle", into: &issues)

        if !slideHasTitle(slide) {
            issues.append(
                ValidationIssue(
                    severity: .warning,
                    code: "PPTX-A11Y-MISSING-SLIDE-TITLE",
                    slideIndex: slideIdx,
                    message: "Slide has no title or title placeholder, which degrades screen-reader navigation."
                )
            )
        }

        if case .picture(let bgAsset) = slide.background {
            validateImageAsset(bgAsset, slideIndex: slideIdx, elementName: "Slide Background", into: &issues)
        }

        let slideBaseBG = resolveSlideBackgroundRGB(slide)

        let totalElements = countElements(in: slide.elements)
        if totalElements > limits.maxElementsPerSlide {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX-LIMIT-ELEMENT-COUNT",
                    slideIndex: slideIdx,
                    message: "Slide contains \(totalElements) elements, exceeding the limit of \(limits.maxElementsPerSlide)."
                )
            )
        }

        for element in slide.elements {
            validateElement(
                element,
                slideIndex: slideIdx,
                allSlideIDs: allSlideIDs,
                slideBaseBG: slideBaseBG,
                into: &issues
            )
        }

        if let notes = slide.notes {
            validateTextBodyStringsAndLinks(
                notes.body,
                slideIndex: slideIdx,
                elementName: "Speaker Notes",
                allSlideIDs: allSlideIDs,
                into: &issues
            )
        }
    }

    private func slideHasTitle(_ slide: Slide) -> Bool {
        if let t = slide.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return true
        }
        for el in slide.elements {
            switch el {
            case .textBox(let tb):
                let isTitlePh = tb.placeholder?.type == "title" || tb.placeholder?.type == "ctrTitle"
                if isTitlePh,
                   !tb.text.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
            case .shape(let sh):
                let isTitlePh = sh.placeholder?.type == "title" || sh.placeholder?.type == "ctrTitle"
                if isTitlePh,
                   let text = sh.text?.plainText.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    return true
                }
            default:
                break
            }
        }
        return false
    }

    private func countElements(in list: [SlideElement], depth: Int = 0) -> Int {
        var total = 0
        for el in list {
            total += 1
            if case .group(let grp) = el, depth < limits.maxXMLDepth {
                total += countElements(in: grp.elements, depth: depth + 1)
            }
        }
        return total
    }

    // MARK: - Element-Level Checks

    private func validateElement(
        _ element: SlideElement,
        slideIndex: Int,
        allSlideIDs: Set<SlideID>,
        slideBaseBG: RGBColor?,
        groupDepth: Int = 0,
        into issues: inout [ValidationIssue]
    ) {
        switch element {
        case .textBox(let tb):
            let label = tb.name ?? "TextBox"
            checkXMLString(tb.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
            checkXMLString(tb.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)
            validateHyperlink(tb.hyperlink, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)
            validateTextBodyStringsAndLinks(tb.text, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)

            let defaultSize = defaultFontSize(for: tb.placeholder)
            validateTextOverflow(
                body: tb.text,
                frame: tb.frame,
                defaultFontSize: defaultSize,
                slideIndex: slideIndex,
                elementName: label,
                into: &issues
            )

            let bg = resolveFillBackgroundRGB(tb.fill, over: slideBaseBG)
            validateContrast(
                body: tb.text,
                backgroundRGB: bg,
                defaultForeground: .scheme(.tx1),
                defaultFontSize: defaultSize,
                slideIndex: slideIndex,
                elementName: label,
                into: &issues
            )

        case .shape(let sh):
            let label = sh.name ?? "AutoShape(\(sh.geometry.ooxmlName))"
            checkXMLString(sh.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
            checkXMLString(sh.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)
            validateHyperlink(sh.hyperlink, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)

            if let body = sh.text {
                validateTextBodyStringsAndLinks(body, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)
                let defaultSize = defaultFontSize(for: sh.placeholder)
                validateTextOverflow(
                    body: body,
                    frame: sh.frame,
                    defaultFontSize: defaultSize,
                    slideIndex: slideIndex,
                    elementName: label,
                    into: &issues
                )

                let bg = resolveFillBackgroundRGB(sh.fill, over: slideBaseBG)
                let fallbackFG: SlideColor = (sh.fill == .none) ? .scheme(.tx1) : .scheme(.lt1)
                validateContrast(
                    body: body,
                    backgroundRGB: bg,
                    defaultForeground: fallbackFG,
                    defaultFontSize: defaultSize,
                    slideIndex: slideIndex,
                    elementName: label,
                    into: &issues
                )
            }

        case .picture(let pic):
            let label = pic.name ?? "Picture"
            checkXMLString(pic.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
            checkXMLString(pic.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)
            validateHyperlink(pic.hyperlink, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)
            validateImageAsset(pic.image, slideIndex: slideIndex, elementName: label, into: &issues)

            if !pic.isDecorative,
               pic.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX-A11Y-MISSING-ALT-TEXT",
                        slideIndex: slideIndex,
                        elementName: label,
                        message: "Non-decorative picture is missing alternative text."
                    )
                )
            }

        case .table(let tblEl):
            let label = tblEl.name ?? "Table"
            checkXMLString(tblEl.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
            checkXMLString(tblEl.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)

            if tblEl.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX-A11Y-MISSING-ALT-TEXT",
                        slideIndex: slideIndex,
                        elementName: label,
                        message: "Table is missing alternative text."
                    )
                )
            }

            validateTable(
                tblEl.table,
                slideIndex: slideIndex,
                elementName: label,
                allSlideIDs: allSlideIDs,
                slideBaseBG: slideBaseBG,
                into: &issues
            )

        case .chart(let chEl):
            let label = chEl.name ?? "Chart"
            checkXMLString(chEl.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
            checkXMLString(chEl.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)

            if chEl.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX-A11Y-MISSING-ALT-TEXT",
                        slideIndex: slideIndex,
                        elementName: label,
                        message: "Chart is missing alternative text."
                    )
                )
            }

            validateChart(chEl.chart, slideIndex: slideIndex, elementName: label, into: &issues)

        case .connector(let cxn):
            checkXMLString(cxn.name, slideIndex: slideIndex, elementName: cxn.name ?? "Connector", context: "element name", into: &issues)

        case .group(let grp):
            let label = grp.name ?? "ShapeGroup"
            checkXMLString(grp.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
            checkXMLString(grp.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)
            let nextDepth = groupDepth + 1
            if nextDepth > limits.maxXMLDepth {
                issues.append(
                    ValidationIssue(
                        severity: .error,
                        code: "PPTX-LIMIT-GROUP-DEPTH",
                        slideIndex: slideIndex,
                        elementName: label,
                        message: "Nested ShapeGroup depth (\(nextDepth)) exceeds the limit of \(limits.maxXMLDepth)."
                    )
                )
                return
            }
            for child in grp.elements {
                validateElement(
                    child,
                    slideIndex: slideIndex,
                    allSlideIDs: allSlideIDs,
                    slideBaseBG: slideBaseBG,
                    groupDepth: nextDepth,
                    into: &issues
                )
            }

        case .preserved(let pres):
            checkXMLString(pres.name, slideIndex: slideIndex, elementName: pres.name ?? "PreservedElement", context: "element name", into: &issues)
        }
    }

    private func defaultFontSize(for placeholder: PlaceholderDescriptor?) -> Double {
        switch placeholder?.type {
        case "title", "ctrTitle": return 36.0
        case "subTitle": return 20.0
        default: return 18.0
        }
    }

    // MARK: - Table, Chart, Media & Text Overflow Checks

    private func validateImageAsset(
        _ asset: ImageAsset,
        slideIndex: Int,
        elementName: String,
        into issues: inout [ValidationIssue]
    ) {
        do {
            let meta = try asset.inspectMetadata(limits: limits)
            if !meta.format.isNativelyEmbeddable {
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX-MEDIA-UNSUPPORTED",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "Image format \"\(meta.format.rawValue)\" is not natively embeddable in standard PowerPoint blips."
                    )
                )
            }
        } catch let error {
            switch error {
            case .securityLimitExceeded(let detail):
                issues.append(
                    ValidationIssue(
                        severity: .error,
                        code: "PPTX-LIMIT-IMAGE-SIZE",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: detail
                    )
                )
            case .unsupportedMediaFormat(let detail):
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX-MEDIA-UNSUPPORTED",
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

    private func validateTable(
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
                    code: "PPTX-A11Y-TABLE-NO-HEADER",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: "Multi-row table does not mark its first row as a header row."
                )
            )
        }

        for (rIdx, row) in table.rows.enumerated() {
            for (cIdx, cell) in row.cells.enumerated() {
                let cellLabel = "\(elementName) [r\(rIdx + 1)c\(cIdx + 1)]"
                validateTextBodyStringsAndLinks(
                    cell.text,
                    slideIndex: slideIndex,
                    elementName: cellLabel,
                    allSlideIDs: allSlideIDs,
                    into: &issues
                )

                let resolvedCellFill: FillStyle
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
                let fallbackFG: SlideColor = (rIdx == 0 && table.hasHeaderRow)
                    ? (table.headerTextColor ?? .scheme(.tx1))
                    : .scheme(.tx1)

                validateContrast(
                    body: cell.text,
                    backgroundRGB: cellBG,
                    defaultForeground: fallbackFG,
                    defaultFontSize: 14.0,
                    slideIndex: slideIndex,
                    elementName: cellLabel,
                    into: &issues
                )
            }
        }

        let rowCount = table.rows.count
        let colCount = table.columnWidths.count
        guard rowCount > 0, colCount > 0 else {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX-TABLE-GRID-INVALID",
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
                    code: "PPTX-TABLE-GRID-INVALID",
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
                while c < colCount && occupied[r][c] {
                    c += 1
                }
                let cSpan = cell.columnSpan
                let rSpan = cell.rowSpan
                if cSpan < 1 || rSpan < 1 || c >= colCount || c + cSpan > colCount || r + rSpan > rowCount {
                    issues.append(
                        ValidationIssue(
                            severity: .error,
                            code: "PPTX-TABLE-GRID-INVALID",
                            slideIndex: slideIndex,
                            elementName: elementName,
                            message: "Table cell span (\(cSpan)x\(rSpan)) at row \(r + 1), column \(c + 1) exceeds \(colCount)x\(rowCount) table grid bounds."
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
                                    code: "PPTX-TABLE-GRID-INVALID",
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
                        code: "PPTX-TABLE-GRID-INVALID",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "Table row \(r + 1) does not cover column \(missingCol + 1) of \(colCount)."
                    )
                )
                return
            }
        }
    }

    private func validateChart(
        _ chart: SlideChart,
        slideIndex: Int,
        elementName: String,
        into issues: inout [ValidationIssue]
    ) {
        checkXMLString(chart.title, slideIndex: slideIndex, elementName: elementName, context: "chart title", into: &issues)
        checkXMLString(chart.numberFormat, slideIndex: slideIndex, elementName: elementName, context: "chart number format", into: &issues)
        for cat in chart.categories {
            checkXMLString(cat, slideIndex: slideIndex, elementName: elementName, context: "chart category", into: &issues)
        }
        for ser in chart.series {
            checkXMLString(ser.name, slideIndex: slideIndex, elementName: elementName, context: "chart series name", into: &issues)
        }

        if chart.categories.isEmpty || chart.series.isEmpty || chart.series.contains(where: { $0.values.isEmpty }) {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX-CHART-EMPTY",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: "Chart must have non-empty categories and at least one series with data values."
                )
            )
        }

        if !chart.categories.isEmpty {
            for (sIdx, ser) in chart.series.enumerated() where ser.values.count != chart.categories.count {
                let sLabel = ser.name.isEmpty ? "Series \(sIdx + 1)" : "\"\(ser.name)\""
                issues.append(
                    ValidationIssue(
                        severity: .warning,
                        code: "PPTX-CHART-SERIES-LENGTH",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "Chart series \(sLabel) has \(ser.values.count) value(s), mismatching category count (\(chart.categories.count))."
                    )
                )
            }
        }
    }

    private func validateTextOverflow(
        body: TextBody,
        frame: SlideFrame,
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
            body,
            availableWidth: frame.width,
            defaultFontSize: defaultFontSize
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
                    code: "PPTX-TEXT-OVERFLOW",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: msg
                )
            )
        }
    }

    // MARK: - XML Character & Hyperlink Validation

    private func validateTextBodyStringsAndLinks(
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
                    run.hyperlink,
                    slideIndex: slideIndex,
                    elementName: elementName,
                    allSlideIDs: allSlideIDs,
                    into: &issues
                )
            }
        }
    }

    private func checkXMLString(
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
                    code: "PPTX-XML-INVALID-CHAR",
                    slideIndex: slideIndex,
                    elementName: elementName,
                    message: "Illegal XML 1.0 character \(hex) in \(context)."
                )
            )
        }
    }

    private func validateHyperlink(
        _ link: SlideHyperlink?,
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
                        code: "PPTX-LINK-UNRESOLVED-SLIDE",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "Internal hyperlink references missing slide ID \"\(targetID.rawValue)\"."
                    )
                )
            }

        case .url(let rawURL, let tooltip):
            checkXMLString(tooltip, slideIndex: slideIndex, elementName: elementName, context: "hyperlink tooltip", into: &issues)
            let cleaned = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let scheme = extractURIScheme(from: cleaned),
                  Self.allowedURLSchemes.contains(scheme) else {
                issues.append(
                    ValidationIssue(
                        severity: .error,
                        code: "PPTX-LINK-UNSAFE-SCHEME",
                        slideIndex: slideIndex,
                        elementName: elementName,
                        message: "External hyperlink \"\(rawURL)\" uses a disallowed or missing URI scheme (allowed: http, https, mailto, file)."
                    )
                )
                return
            }

        case .nextSlide(let tooltip),
             .previousSlide(let tooltip),
             .firstSlide(let tooltip),
             .lastSlide(let tooltip):
            checkXMLString(tooltip, slideIndex: slideIndex, elementName: elementName, context: "hyperlink tooltip", into: &issues)
        }
    }

    private func extractURIScheme(from uri: String) -> String? {
        let stripped = uri.unicodeScalars.drop { $0.value <= 0x20 }
        guard let colonIdx = stripped.firstIndex(of: ":") else {
            return nil
        }
        let prefix = stripped[..<colonIdx]
        guard let first = prefix.first,
              (first.value >= 65 && first.value <= 90) || (first.value >= 97 && first.value <= 122) else {
            return nil
        }
        for scalar in prefix.dropFirst() {
            let v = scalar.value
            let isAlpha = (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isDigit = (v >= 48 && v <= 57)
            let isAllowedPunct = v == 43 || v == 45 || v == 46 // +, -, .
            if !isAlpha && !isDigit && !isAllowedPunct {
                return nil
            }
        }
        return String(String.UnicodeScalarView(prefix)).lowercased()
    }

    // MARK: - WCAG 2.1 AA Static Color & Contrast Resolution

    private struct RGBColor: Hashable {
        var r: Double // 0.0 ... 1.0
        var g: Double // 0.0 ... 1.0
        var b: Double // 0.0 ... 1.0
        var alpha: Double = 1.0

        func composited(over bg: RGBColor) -> RGBColor {
            let a = min(max(alpha, 0), 1)
            return RGBColor(
                r: r * a + bg.r * (1.0 - a),
                g: g * a + bg.g * (1.0 - a),
                b: b * a + bg.b * (1.0 - a),
                alpha: 1.0
            )
        }

        var relativeLuminance: Double {
            func linearize(_ c: Double) -> Double {
                let clamped = min(max(c, 0), 1)
                return clamped <= 0.04045 ? (clamped / 12.92) : pow((clamped + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
        }

        func contrastRatio(against other: RGBColor) -> Double {
            let l1 = relativeLuminance
            let l2 = other.relativeLuminance
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        var hexDescription: String {
            let ri = Int((min(max(r, 0), 1) * 255.0).rounded())
            let gi = Int((min(max(g, 0), 1) * 255.0).rounded())
            let bi = Int((min(max(b, 0), 1) * 255.0).rounded())
            return String(format: "#%02X%02X%02X", ri, gi, bi)
        }
    }

    private func resolveSlideBackgroundRGB(_ slide: Slide) -> RGBColor? {
        guard let bg = slide.background else {
            return resolveColor(.scheme(.bg1))
        }
        switch bg {
        case .solid(let color):
            guard let c = resolveColor(color) else { return nil }
            if c.alpha < 1.0, let master = resolveColor(.scheme(.bg1)) {
                return c.composited(over: master)
            }
            return c
        case .linearGradient, .picture:
            return nil
        }
    }

    private func resolveFillBackgroundRGB(_ fill: FillStyle, over slideBG: RGBColor?) -> RGBColor? {
        switch fill {
        case .none:
            return slideBG
        case .solid(let color):
            guard let c = resolveColor(color) else { return nil }
            if c.alpha < 1.0 {
                guard let slideBG else { return c.alpha >= 0.99 ? c : nil }
                return c.composited(over: slideBG)
            }
            return c
        case .linearGradient:
            return nil
        }
    }

    private func validateContrast(
        body: TextBody,
        backgroundRGB: RGBColor?,
        defaultForeground: SlideColor,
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
                if let highlight = run.style.highlight, let hlRGB = resolveColor(highlight) {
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
                guard let rawFG = resolveColor(fgSlideColor) else { continue }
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
                                code: "PPTX-A11Y-LOW-CONTRAST",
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

    private func resolveColor(_ color: SlideColor) -> RGBColor? {
        switch color {
        case .rgb(let r, let g, let b):
            return RGBColor(r: Double(r) / 255.0, g: Double(g) / 255.0, b: Double(b) / 255.0, alpha: 1.0)

        case .scheme(let sc):
            if sc == .phClr { return nil }
            guard let (r, g, b) = presentation.theme.palette.resolve(
                sc,
                isDarkMaster: presentation.theme.usesDarkMasterBackground
            ) else {
                return nil
            }
            return RGBColor(r: Double(r) / 255.0, g: Double(g) / 255.0, b: Double(b) / 255.0, alpha: 1.0)

        case .system(_, let lastRGB):
            return parseHexRGB(lastRGB)

        case .preset(let name):
            guard let hex = Self.presetColorHex[name.lowercased()] else { return nil }
            return parseHexRGB(hex)

        case .modified(let base, let transforms):
            guard var rgb = resolveColor(base) else { return nil }
            for transform in transforms {
                rgb = applyTransform(transform, to: rgb)
            }
            return rgb
        }
    }

    private func parseHexRGB(_ hex: String) -> RGBColor? {
        let raw = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard raw.count == 6, let val = UInt32(raw, radix: 16) else { return nil }
        return RGBColor(
            r: Double((val >> 16) & 0xFF) / 255.0,
            g: Double((val >> 8) & 0xFF) / 255.0,
            b: Double(val & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    private func applyTransform(_ transform: ColorTransform, to color: RGBColor) -> RGBColor {
        var out = color
        switch transform {
        case .alpha(let pct):
            out.alpha = min(max(pct / 100.0, 0), 1)
        case .tint(let pct):
            let t = min(max(pct / 100.0, 0), 1)
            out.r = out.r * t + (1.0 - t)
            out.g = out.g * t + (1.0 - t)
            out.b = out.b * t + (1.0 - t)
        case .shade(let pct):
            let s = min(max(pct / 100.0, 0), 1)
            out.r *= s
            out.g *= s
            out.b *= s
        case .luminanceModulation(let pct):
            let factor = max(pct / 100.0, 0)
            var (h, s, l) = rgbToHSL(out.r, out.g, out.b)
            l = min(max(l * factor, 0), 1)
            (out.r, out.g, out.b) = hslToRGB(h, s, l)
        case .luminanceOffset(let pct):
            let delta = min(max(pct / 100.0, -1), 1)
            var (h, s, l) = rgbToHSL(out.r, out.g, out.b)
            l = min(max(l + delta, 0), 1)
            (out.r, out.g, out.b) = hslToRGB(h, s, l)
        case .saturationModulation(let pct):
            let factor = max(pct / 100.0, 0)
            var (h, s, l) = rgbToHSL(out.r, out.g, out.b)
            s = min(max(s * factor, 0), 1)
            (out.r, out.g, out.b) = hslToRGB(h, s, l)
        }
        return out
    }

    private func rgbToHSL(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let l = (maxC + minC) / 2.0
        let delta = maxC - minC
        guard delta > 1e-9 else { return (0, 0, l) }

        let s = l > 0.5 ? delta / (2.0 - maxC - minC) : delta / (maxC + minC)
        var h: Double
        if maxC == r {
            h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            if h < 0 { h += 6.0 }
        } else if maxC == g {
            h = ((b - r) / delta) + 2.0
        } else {
            h = ((r - g) / delta) + 4.0
        }
        h /= 6.0
        return (h, s, l)
    }

    private func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        guard s > 1e-9 else { return (l, l, l) }
        func hueToRGB(_ p: Double, _ q: Double, _ tIn: Double) -> Double {
            var t = tIn
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 1.0 / 2.0 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }
        let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
        let p = 2.0 * l - q
        return (
            hueToRGB(p, q, h + 1.0 / 3.0),
            hueToRGB(p, q, h),
            hueToRGB(p, q, h - 1.0 / 3.0)
        )
    }

    private static let presetColorHex: [String: String] = [
        "black": "000000",
        "white": "FFFFFF",
        "red": "FF0000",
        "lime": "00FF00",
        "green": "008000",
        "blue": "0000FF",
        "yellow": "FFFF00",
        "cyan": "00FFFF",
        "aqua": "00FFFF",
        "magenta": "FF00FF",
        "fuchsia": "FF00FF",
        "silver": "C0C0C0",
        "gray": "808080",
        "grey": "808080",
        "maroon": "800000",
        "olive": "808000",
        "purple": "800080",
        "teal": "008080",
        "navy": "000080",
        "orange": "FFA500",
        "darkgray": "A9A9A9",
        "darkgrey": "A9A9A9",
        "lightgray": "D3D3D3",
        "lightgrey": "D3D3D3",
        "whitesmoke": "F5F5F5"
    ]
}
