import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX

// MARK: - Package-Level CDR External & Active Vector Scrubber

enum DocumentSanitizerPackageScrubber {
    private static let dangerousRelSuffixes: [String] = [
        "/attachedtemplate", "/mailmergesource", "/mailmergeheadersource",
        "/recipientdata", "/odso", "/subdocument", "/afchunk", "/frame",
        "/externallink", "/externallinkpath", "/connections", "/querytable"
    ]

    private static let droppedWordTags: Set<String> = [
        "attachedTemplate", "mailMerge", "frameset", "altChunk", "subDoc"
    ]

    private static let xmlMarkerTokens: [Data] = [
        "attachedTemplate", "mailMerge", "frameset", "altChunk", "subDoc",
        "externalReferences", "hlinkClick", "hlinkHover", "ppaction://",
        "fldSimple", "instrText"
    ].map { Data($0.utf8) }

    static func scrubWordIfNeeded(_ doc: inout WordDocument, report: inout SanitizeReport) {
        let savedVariant = doc.variant
        guard let rawData = try? doc.data(),
              let cleanData = scrubPackageData(rawData, removedLinks: &report.removedExternalLinks),
              var reloaded = try? WordDocument(data: cleanData, allowMacroAndTemplateVariants: true) else {
            return
        }
        reloaded.variant = savedVariant
        doc = reloaded
    }

    static func scrubWorkbookIfNeeded(_ book: inout Workbook, report: inout SanitizeReport) {
        let savedVariant = book.variant
        guard let rawData = try? book.data(),
              let cleanData = scrubPackageData(rawData, removedLinks: &report.removedExternalLinks),
              var reloaded = try? Workbook(data: cleanData, allowMacroAndTemplateVariants: true) else {
            return
        }
        reloaded.variant = savedVariant
        book = reloaded
    }

    static func scrubPresentationIfNeeded(_ pres: inout Presentation, report: inout SanitizeReport) {
        let savedVariant = pres.variant
        guard let rawData = try? pres.data(),
              let cleanData = scrubPackageData(rawData, removedLinks: &report.removedExternalLinks),
              var reloaded = try? Presentation(data: cleanData, allowMacroAndTemplateVariants: true) else {
            return
        }
        reloaded.variant = savedVariant
        pres = reloaded
    }

    static func scrubPackageData(_ rawData: Data, removedLinks: inout Int) -> Data? {
        guard var package = try? OPCPackage(data: rawData) else { return nil }
        var modified = false
        var removedCount = 0

        var removedParts = Set<String>()
        for partPath in package.partPaths {
            let norm = OPCPackage.normalizePartPath(partPath)
            let lower = norm.lowercased()
            if lower.hasPrefix("/xl/externallinks/")
                || lower == "/xl/connections.xml"
                || lower.hasPrefix("/xl/querytables/") {
                for rel in package.relationships(for: norm) where rel.isExternal {
                    removedCount += 1
                }
                removedParts.insert(lower)
                package.removePart(norm)
                modified = true
            }
        }

        var removedRelIDsByPart: [String: Set<String>] = [:]
        for (sourceKey, rels) in Array(package.relationshipsByPart) {
            let normSource = OPCPackage.normalizePartPath(sourceKey)
            var keptRels: [OPCRelationship] = []
            var removedIDs = Set<String>()
            for rel in rels {
                let lowerType = rel.type.lowercased()
                let isDangerousType = dangerousRelSuffixes.contains { lowerType.hasSuffix($0) }
                var pointsToRemovedPart = false
                if !rel.isExternal,
                   let resolved = OPCPackage.resolveInternalTarget(of: rel, relativeTo: normSource),
                   removedParts.contains(resolved.lowercased()) {
                    pointsToRemovedPart = true
                }
                if rel.isExternal || isDangerousType || pointsToRemovedPart {
                    removedIDs.insert(rel.id)
                    if rel.isExternal || (!pointsToRemovedPart && isDangerousType) {
                        removedCount += 1
                    }
                    modified = true
                } else {
                    keptRels.append(rel)
                }
            }
            if !removedIDs.isEmpty {
                package.relationshipsByPart[sourceKey] = keptRels
                removedRelIDsByPart[normSource.lowercased()] = removedIDs
            }
        }

        for partPath in package.partPaths {
            let norm = OPCPackage.normalizePartPath(partPath)
            let lower = norm.lowercased()
            guard lower.hasSuffix(".xml") else { continue }
            let removedIDs = removedRelIDsByPart[lower] ?? []
            if removedIDs.isEmpty, let bytes = package.partData(norm) {
                let hasMarker = xmlMarkerTokens.contains { bytes.range(of: $0) != nil }
                if !hasMarker { continue }
            }
            guard var xmlDoc = try? package.xmlPart(norm) else { continue }
            var xmlChanged = false
            scrubXMLElement(
                &xmlDoc.root,
                removedRelIDs: removedIDs,
                removedCount: &removedCount,
                changed: &xmlChanged
            )
            if xmlChanged {
                let contentType = package.overrideContentTypes[norm]
                try? package.setXMLPart(norm, contentType: contentType, document: xmlDoc)
                modified = true
            }
        }

        guard modified, let serialized = try? package.serialize() else { return nil }
        removedLinks += removedCount
        return serialized
    }

    private static func scrubXMLElement(
        _ element: inout CoreXMLElement,
        removedRelIDs: Set<String>,
        removedCount: inout Int,
        changed: inout Bool
    ) {
        if !removedRelIDs.isEmpty {
            let beforeAttrCount = element.attributes.count
            element.attributes.removeAll { removedRelIDs.contains($0.value) }
            if element.attributes.count != beforeAttrCount { changed = true }
        }

        if element.localName == "p" {
            let strippedFields = scrubComplexFieldsInParagraph(&element)
            if strippedFields > 0 {
                removedCount += strippedFields
                changed = true
            }
        }

        var keptChildren: [SwiftOfficeCore.XMLChild] = []
        keptChildren.reserveCapacity(element.children.count)

        for node in element.children {
            guard case .element(var child) = node else {
                keptChildren.append(node)
                continue
            }
            if droppedWordTags.contains(child.localName) || child.localName == "externalReferences" {
                changed = true
                continue
            }
            if child.localName == "hlinkClick" || child.localName == "hlinkHover" {
                let rId = child.attribute(localName: "id")
                let action = child.attribute(localName: "action")
                let lostRel = rId.map { removedRelIDs.contains($0) } ?? false
                let badAction = action.map(UnsafeLinkDetector.isUnsafeActionURI) ?? false
                if lostRel || badAction || (rId == nil && action == nil) {
                    if badAction && !lostRel { removedCount += 1 }
                    changed = true
                    continue
                }
            }
            if child.localName == "hyperlink",
               let rId = child.attribute(localName: "id"),
               removedRelIDs.contains(rId) {
                changed = true
                if element.localName == "hyperlinks" {
                    if child.attribute(localName: "location") != nil {
                        child.attributes.removeAll { $0.localName == "id" }
                        keptChildren.append(.element(child))
                    }
                    continue
                }
                if child.attribute(localName: "anchor") != nil {
                    child.attributes.removeAll { $0.localName == "id" }
                    scrubXMLElement(
                        &child,
                        removedRelIDs: removedRelIDs,
                        removedCount: &removedCount,
                        changed: &changed
                    )
                    keptChildren.append(.element(child))
                } else {
                    scrubXMLElement(
                        &child,
                        removedRelIDs: removedRelIDs,
                        removedCount: &removedCount,
                        changed: &changed
                    )
                    keptChildren.append(contentsOf: child.children)
                }
                continue
            }

            if child.localName == "fldSimple",
               let instr = child.attribute(localName: "instr"),
               UnsafeLinkDetector.wordFieldIsUnsafe(instr) {
                removedCount += 1
                changed = true
                scrubXMLElement(
                    &child,
                    removedRelIDs: removedRelIDs,
                    removedCount: &removedCount,
                    changed: &changed
                )
                keptChildren.append(contentsOf: child.children)
                continue
            }

            scrubXMLElement(
                &child,
                removedRelIDs: removedRelIDs,
                removedCount: &removedCount,
                changed: &changed
            )
            if child.localName == "hyperlinks" && child.elementChildren.isEmpty {
                changed = true
                continue
            }
            keptChildren.append(.element(child))
        }
        element.children = keptChildren
    }
}

extension DocumentSanitizerPackageScrubber {
    private struct FieldAccumulator {
        var instrText = ""
        var inResult = false
        var preSeparateNodes: [SwiftOfficeCore.XMLChild] = []
        var resultNodes: [SwiftOfficeCore.XMLChild] = []
    }

    static func scrubComplexFieldsInParagraph(_ paragraph: inout CoreXMLElement) -> Int {
        let hasFldChar = paragraph.elementChildren.contains { run in
            run.localName == "r" && run.firstChild(localName: "fldChar") != nil
        }
        guard hasFldChar else { return 0 }

        var strippedCount = 0
        var stack: [FieldAccumulator] = []
        var output: [SwiftOfficeCore.XMLChild] = []

        func emitToActiveOrOutput(_ nodes: [SwiftOfficeCore.XMLChild]) {
            if stack.isEmpty {
                output.append(contentsOf: nodes)
            } else if stack[stack.count - 1].inResult {
                stack[stack.count - 1].resultNodes.append(contentsOf: nodes)
            } else {
                stack[stack.count - 1].preSeparateNodes.append(contentsOf: nodes)
            }
        }

        for node in paragraph.children {
            guard case .element(let run) = node,
                  run.localName == "r",
                  let fldChar = run.firstChild(localName: "fldChar"),
                  let kind = fldChar.attribute(localName: "fldCharType")?.lowercased() else {
                if !stack.isEmpty,
                   case .element(let run) = node,
                   run.localName == "r",
                   !stack[stack.count - 1].inResult {
                    for child in run.children(localName: "instrText") {
                        stack[stack.count - 1].instrText += child.textContent
                    }
                }
                emitToActiveOrOutput([node])
                continue
            }

            switch kind {
            case "begin":
                stack.append(FieldAccumulator(preSeparateNodes: [node]))
            case "separate":
                if !stack.isEmpty {
                    stack[stack.count - 1].inResult = true
                    stack[stack.count - 1].preSeparateNodes.append(node)
                } else {
                    output.append(node)
                }
            case "end":
                guard let finished = stack.popLast() else {
                    output.append(node)
                    continue
                }
                if UnsafeLinkDetector.wordFieldIsUnsafe(finished.instrText) {
                    strippedCount += 1
                    emitToActiveOrOutput(finished.resultNodes)
                } else {
                    emitToActiveOrOutput(finished.preSeparateNodes + finished.resultNodes + [node])
                }
            default:
                emitToActiveOrOutput([node])
            }
        }

        for unclosed in stack {
            if UnsafeLinkDetector.wordFieldIsUnsafe(unclosed.instrText) {
                strippedCount += 1
                output.append(contentsOf: unclosed.resultNodes)
            } else {
                output.append(contentsOf: unclosed.preSeparateNodes + unclosed.resultNodes)
            }
        }

        if strippedCount > 0 {
            paragraph.children = output
        }
        return strippedCount
    }
}
