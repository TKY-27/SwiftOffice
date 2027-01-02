import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

extension Presentation {
    /// Checks slide size, IDs, links, tables, charts, colors, pictures, text that does not fit, and accessibility.
    ///
    /// A report without errors does not guarantee that saving works: a picture that cannot be read is only a warning.
    /// Many errors do not stop saving, unless `PresentationWriteOptions.validatesBeforeWriting` is set.
    public func validate(limits: SecurityLimits = .standard) -> ValidationReport {
        PresentationValidator(presentation: self, limits: limits).validate()
    }
}

struct PresentationValidator {
    static let minSlideAxisEMU: Int64 = 914_400
    static let maxSlideAxisEMU: Int64 = 51_206_400

    let presentation: Presentation
    let limits: SecurityLimits

    func validate() -> ValidationReport {
        var issues = presentation.importIssues + presentation.colorIssues()

        validateSlideSize(into: &issues)
        validateDocumentProperties(into: &issues)
        if let store = presentation.preservedStore {
            issues += store.importedPackage?.missingRelationshipIssues(code: "PPTX_MISSING_RELATIONSHIP", limits: limits) ?? []
            checkNamespaces(store.preservedPresentationNodes, attributes: store.presentationRootAttributes, slideIndex: nil, into: &issues)
        }

        if presentation.slides.count > limits.maxSlideCount {
            let countMsg = "Presentation contains \(presentation.slides.count) slides,"
                + " exceeding the limit of \(limits.maxSlideCount)."
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX_LIMIT_SLIDE_COUNT",
                    message: countMsg
                )
            )
        }

        let resolvedNums = Presentation.resolveNumericSlideIDs(for: presentation.slides)
        var allSlideIDs: Set<SlideID> = []
        var seenSlideIDs: Set<SlideID> = []
        for (idx, slide) in presentation.slides.enumerated() {
            allSlideIDs.insert(slide.id)
            if Presentation.explicitNumericSlideID(slide.id) == nil {
                allSlideIDs.insert(SlideID("slide-\(resolvedNums[idx])"))
            }
            if !seenSlideIDs.insert(slide.id).inserted {
                issues.append(
                    ValidationIssue(
                        severity: .error,
                        code: "PPTX_MODEL_DUPLICATE_SLIDE_ID",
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
            validateAnimations(of: slide, at: slideIdx, into: &issues)
        }

        return ValidationReport(issues: issues)
    }
}

// MARK: - Presentation and Slide Checks

extension PresentationValidator {
    private func checkNamespaces(
        _ nodes: [SwiftOfficeCore.XMLElement], attributes: [SwiftOfficeCore.XMLAttribute],
        slideIndex: Int?, into issues: inout [ValidationIssue]
    ) {
        let root = SwiftOfficeCore.XMLElement("root", attributes: attributes, children: nodes.map(XMLChild.element))
        let standard = ["p": OPCNamespaces.presentationML, "a": OPCNamespaces.drawingML, "r": OPCNamespaces.relationships]
        if let prefix = root.unboundPrefix(inheriting: standard) {
            issues.append(ValidationIssue(
                severity: .error, code: "PPTX_XML_UNBOUND_PREFIX", slideIndex: slideIndex,
                message: "Undeclared XML namespace prefix '\(prefix)'."
            ))
        }
    }

    private func validateAnimations(of slide: Slide, at slideIndex: Int, into issues: inout [ValidationIssue]) {
        let targets = slide.animatedShapeIDs
        guard !targets.isEmpty else { return }
        let shapes = SlideShapeIDAllocator(for: slide.withUniqueAnimatedShapes(original: nil)).reservedExplicit
        for id in targets.sorted() where Int(exactly: id).map(shapes.contains) != true {
            issues.append(ValidationIssue(
                severity: .warning, code: "PPTX_ANIMATION_TARGET", slideIndex: slideIndex,
                message: "An animation is for the shape with the number \(id), which is not on the slide."
            ))
        }
    }

    func validateSlideSize(into issues: inout [ValidationIssue]) {
        let w = presentation.slideSize.width.emu
        let h = presentation.slideSize.height.emu
        if w < Self.minSlideAxisEMU || w > Self.maxSlideAxisEMU
            || h < Self.minSlideAxisEMU || h > Self.maxSlideAxisEMU {
            let boundsMsg = "Slide size (\(w) x \(h) EMU) is outside ECMA-376 bounds"
                + " (\(Self.minSlideAxisEMU)...\(Self.maxSlideAxisEMU) EMU)."
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX_MODEL_SLIDE_SIZE",
                    message: boundsMsg
                )
            )
        }
    }

    func validateDocumentProperties(into issues: inout [ValidationIssue]) {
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

    func validateSlide(
        _ slide: Slide,
        at slideIdx: Int,
        allSlideIDs: Set<SlideID>,
        into issues: inout [ValidationIssue]
    ) {
        checkNamespaces(slide.preservedSlideNodes, attributes: slide.preservedRootAttributes, slideIndex: slideIdx, into: &issues)
        checkXMLString(slide.title, slideIndex: slideIdx, elementName: "Slide Title", context: "slide title", into: &issues)
        checkXMLString(slide.subtitle, slideIndex: slideIdx, elementName: "Slide Subtitle", context: "slide subtitle", into: &issues)

        if !slideHasTitle(slide) {
            issues.append(
                ValidationIssue(
                    severity: .warning,
                    code: "PPTX_A11Y_MISSING_SLIDE_TITLE",
                    slideIndex: slideIdx,
                    message: "Slide has no title or title placeholder, which degrades screen-reader navigation."
                )
            )
        }

        if case .picture(let bgAsset, _) = slide.background {
            validateImageAsset(bgAsset, slideIndex: slideIdx, elementName: "Slide Background", into: &issues)
        }

        let slideBaseBG = resolveSlideBackgroundRGB(slide)
        let totalElements = countElements(in: slide.elements)
        if totalElements > limits.maxElementsPerSlide {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX_LIMIT_ELEMENT_COUNT",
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

        for (cIdx, comment) in slide.comments.enumerated() {
            let label = "SlideComment #\(cIdx + 1)"
            checkXMLString(comment.author, slideIndex: slideIdx, elementName: label, context: "comment author", into: &issues)
            checkXMLString(comment.initials, slideIndex: slideIdx, elementName: label, context: "comment initials", into: &issues)
            checkXMLString(comment.text, slideIndex: slideIdx, elementName: label, context: "comment text", into: &issues)
        }
    }

    private func slideHasTitle(_ slide: Slide) -> Bool {
        !(slide.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func countElements(in list: [PageElement], depth: Int = 0) -> Int {
        var total = 0
        for el in list {
            total += 1
            if case .group(let grp) = el, depth < limits.maxXMLDepth {
                total += countElements(in: grp.elements, depth: depth + 1)
            }
        }
        return total
    }
}

// MARK: - Element-Level Checks

extension PresentationValidator {
    func validateElement(
        _ element: PageElement,
        slideIndex: Int,
        allSlideIDs: Set<SlideID>,
        slideBaseBG: RGBColor?,
        groupDepth: Int = 0,
        into issues: inout [ValidationIssue]
    ) {
        switch element {
        case .textBox(let tb):
            validateTextBoxElement(tb, slideIndex: slideIndex, allSlideIDs: allSlideIDs, slideBaseBG: slideBaseBG, into: &issues)
        case .shape(let sh):
            validateShapeElement(sh, slideIndex: slideIndex, allSlideIDs: allSlideIDs, slideBaseBG: slideBaseBG, into: &issues)
        case .picture(let pic):
            validatePictureElement(pic, slideIndex: slideIndex, allSlideIDs: allSlideIDs, into: &issues)
        case .table(let tblEl):
            validateTableElement(tblEl, slideIndex: slideIndex, allSlideIDs: allSlideIDs, slideBaseBG: slideBaseBG, into: &issues)
        case .chart(let chEl):
            validateChartElement(chEl, slideIndex: slideIndex, into: &issues)
        case .connector(let cxn):
            checkXMLString(
                cxn.name, slideIndex: slideIndex, elementName: cxn.name ?? "Connector",
                context: "element name", into: &issues
            )
        case .group(let grp):
            validateGroupElement(
                grp, slideIndex: slideIndex, allSlideIDs: allSlideIDs,
                slideBaseBG: slideBaseBG, groupDepth: groupDepth, into: &issues
            )
        case .preserved(let pres):
            checkNamespaces([pres.xml], attributes: presentation.slides[slideIndex].preservedRootAttributes,
                            slideIndex: slideIndex, into: &issues)
            checkXMLString(
                pres.name, slideIndex: slideIndex, elementName: pres.name ?? "PreservedElement",
                context: "element name", into: &issues
            )
        }
    }

    private func validatePlaceholder(
        _ placeholder: PlaceholderDescriptor?, slideIndex: Int, elementName: String, into issues: inout [ValidationIssue]
    ) {
        guard let kind = placeholder?.kind, !PlaceholderDescriptor.Kind.known.contains(kind) else { return }
        issues.append(ValidationIssue(
            severity: .error, code: "PPTX_INVALID_PLACEHOLDER", location: .slide(slideIndex), elementName: elementName,
            message: "PowerPoint has no placeholder of the kind '\(kind.rawValue)'."
        ))
    }

    private func validateTextBoxElement(
        _ tb: TextBox,
        slideIndex: Int,
        allSlideIDs: Set<SlideID>,
        slideBaseBG: RGBColor?,
        into issues: inout [ValidationIssue]
    ) {
        let label = tb.name ?? "TextBox"
        validatePlaceholder(tb.placeholder, slideIndex: slideIndex, elementName: label, into: &issues)
        checkXMLString(tb.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
        checkXMLString(tb.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)
        validateHyperlink(tb.hyperlink, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)
        validateTextBodyStringsAndLinks(tb.text, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)

        let defaultSize = defaultFontSize(for: tb.placeholder)
        validateTextOverflow(
            body: tb.text, frame: tb.frame, defaultFontSize: defaultSize,
            slideIndex: slideIndex, elementName: label, into: &issues
        )

        let bg = resolveFillBackgroundRGB(tb.fill, over: slideBaseBG)
        validateContrast(
            body: tb.text, backgroundRGB: bg, defaultForeground: .scheme(.text1),
            defaultFontSize: defaultSize, slideIndex: slideIndex, elementName: label, into: &issues
        )
    }

    private func validateShapeElement(
        _ sh: AutoShape,
        slideIndex: Int,
        allSlideIDs: Set<SlideID>,
        slideBaseBG: RGBColor?,
        into issues: inout [ValidationIssue]
    ) {
        let label = sh.name ?? "AutoShape(\(sh.geometry.ooxmlName))"
        validatePlaceholder(sh.placeholder, slideIndex: slideIndex, elementName: label, into: &issues)
        checkXMLString(sh.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
        checkXMLString(sh.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)
        validateHyperlink(sh.hyperlink, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)

        if let body = sh.text {
            validateTextBodyStringsAndLinks(body, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)
            let defaultSize = defaultFontSize(for: sh.placeholder)
            validateTextOverflow(
                body: body, frame: sh.frame, defaultFontSize: defaultSize,
                slideIndex: slideIndex, elementName: label, into: &issues
            )

            let bg = resolveFillBackgroundRGB(sh.fill, over: slideBaseBG)
            let fallbackFG: OfficeColor = (sh.fill == .none) ? .scheme(.text1) : .scheme(.light1)
            validateContrast(
                body: body, backgroundRGB: bg, defaultForeground: fallbackFG,
                defaultFontSize: defaultSize, slideIndex: slideIndex, elementName: label, into: &issues
            )
        }
    }

    private func validatePictureElement(
        _ pic: Picture,
        slideIndex: Int,
        allSlideIDs: Set<SlideID>,
        into issues: inout [ValidationIssue]
    ) {
        let label = pic.name ?? "Picture"
        validatePlaceholder(pic.placeholder, slideIndex: slideIndex, elementName: label, into: &issues)
        checkXMLString(pic.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
        checkXMLString(pic.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)
        validateHyperlink(pic.hyperlink, slideIndex: slideIndex, elementName: label, allSlideIDs: allSlideIDs, into: &issues)
        validateImageAsset(pic.image, slideIndex: slideIndex, elementName: label, into: &issues)

        if let extTarget = pic.media?.externalTarget {
            checkXMLString(extTarget, slideIndex: slideIndex, elementName: label, context: "media external target", into: &issues)
        }

        if !pic.isDecorative,
           pic.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            issues.append(
                ValidationIssue(
                    severity: .warning,
                    code: "PPTX_A11Y_MISSING_ALT_TEXT",
                    slideIndex: slideIndex,
                    elementName: label,
                    message: "Non-decorative picture is missing alternative text."
                )
            )
        }
    }

    private func validateTableElement(
        _ tblEl: SlideTableElement,
        slideIndex: Int,
        allSlideIDs: Set<SlideID>,
        slideBaseBG: RGBColor?,
        into issues: inout [ValidationIssue]
    ) {
        let label = tblEl.name ?? "Table"
        checkXMLString(tblEl.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
        checkXMLString(tblEl.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)

        if tblEl.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            issues.append(
                ValidationIssue(
                    severity: .warning,
                    code: "PPTX_A11Y_MISSING_ALT_TEXT",
                    slideIndex: slideIndex,
                    elementName: label,
                    message: "Table is missing alternative text."
                )
            )
        }

        validateTable(
            tblEl.table, slideIndex: slideIndex, elementName: label,
            allSlideIDs: allSlideIDs, slideBaseBG: slideBaseBG, into: &issues
        )
    }

    private func validateChartElement(
        _ chEl: ChartElement,
        slideIndex: Int,
        into issues: inout [ValidationIssue]
    ) {
        let label = chEl.name ?? "Chart"
        checkXMLString(chEl.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
        checkXMLString(chEl.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)

        if chEl.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            issues.append(
                ValidationIssue(
                    severity: .warning,
                    code: "PPTX_A11Y_MISSING_ALT_TEXT",
                    slideIndex: slideIndex,
                    elementName: label,
                    message: "Chart is missing alternative text."
                )
            )
        }

        validateChart(chEl.chart, slideIndex: slideIndex, elementName: label, into: &issues)
        checkWorkbook(of: chEl, slideIndex: slideIndex, elementName: label, into: &issues)
    }

    private func validateGroupElement(
        _ grp: ShapeGroup,
        slideIndex: Int,
        allSlideIDs: Set<SlideID>,
        slideBaseBG: RGBColor?,
        groupDepth: Int,
        into issues: inout [ValidationIssue]
    ) {
        let label = grp.name ?? "ShapeGroup"
        checkXMLString(grp.name, slideIndex: slideIndex, elementName: label, context: "element name", into: &issues)
        checkXMLString(grp.altText, slideIndex: slideIndex, elementName: label, context: "alt text", into: &issues)
        let nextDepth = groupDepth + 1
        if nextDepth > limits.maxXMLDepth {
            issues.append(
                ValidationIssue(
                    severity: .error,
                    code: "PPTX_LIMIT_GROUP_DEPTH",
                    slideIndex: slideIndex,
                    elementName: label,
                    message: "Nested ShapeGroup depth (\(nextDepth)) exceeds the limit of \(limits.maxXMLDepth)."
                )
            )
            return
        }
        for child in grp.elements {
            validateElement(
                child, slideIndex: slideIndex, allSlideIDs: allSlideIDs,
                slideBaseBG: slideBaseBG, groupDepth: nextDepth, into: &issues
            )
        }
    }

    func defaultFontSize(for placeholder: PlaceholderDescriptor?) -> Double {
        switch placeholder?.kind {
        case .title, .centeredTitle: return 36.0
        case .subtitle: return 20.0
        default: return 18.0
        }
    }
}
