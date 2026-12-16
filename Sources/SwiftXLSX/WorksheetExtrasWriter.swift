import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Worksheet {
    func buildDataValidationsElement() -> SwiftOfficeCore.XMLElement? {
        guard !dataValidations.isEmpty else { return nil }
        var dvNodes: [SwiftOfficeCore.XMLElement] = []
        for dv in dataValidations where !dv.ranges.isEmpty {
            let sqref = SpreadsheetXML.formatSqref(dv.ranges)
            guard !sqref.isEmpty else { continue }
            var attrs: [(String, String)] = []
            if dv.type != .none { attrs.append(("type", dv.type.rawValue)) }
            if dv.errorStyle != .stop { attrs.append(("errorStyle", dv.errorStyle.rawValue)) }
            if let op = dv.operator, op != .between { attrs.append(("operator", op.rawValue)) }
            if dv.allowBlank { attrs.append(("allowBlank", "1")) }
            if dv.showInputMessage { attrs.append(("showInputMessage", "1")) }
            if dv.showErrorMessage { attrs.append(("showErrorMessage", "1")) }
            if let et = dv.errorTitle, !et.isEmpty { attrs.append(("errorTitle", et)) }
            if let err = dv.error, !err.isEmpty { attrs.append(("error", err)) }
            if let pt = dv.promptTitle, !pt.isEmpty { attrs.append(("promptTitle", pt)) }
            if let pr = dv.prompt, !pr.isEmpty { attrs.append(("prompt", pr)) }
            attrs.append(("sqref", sqref))

            var children: [SwiftOfficeCore.XMLElement] = []
            if let f1 = dv.formula1, !f1.isEmpty {
                let clean1 = f1.hasPrefix("=") ? String(f1.dropFirst()) : f1
                children.append(
                    SwiftOfficeCore.XMLElement("formula1", text: ExcelNameNormalizer.qualifyFormulaForXML(clean1))
                )
            }
            if let f2 = dv.formula2, !f2.isEmpty {
                let clean2 = f2.hasPrefix("=") ? String(f2.dropFirst()) : f2
                children.append(
                    SwiftOfficeCore.XMLElement("formula2", text: ExcelNameNormalizer.qualifyFormulaForXML(clean2))
                )
            }
            dvNodes.append(SwiftOfficeCore.XMLElement("dataValidation", attrs, elements: children))
        }
        guard !dvNodes.isEmpty else { return nil }
        return SwiftOfficeCore.XMLElement(
            "dataValidations",
            [("count", String(dvNodes.count))],
            elements: dvNodes
        )
    }

    func buildConditionalFormattingElements(styles: inout SpreadsheetStyles) throws -> [SwiftOfficeCore.XMLElement] {
        guard !conditionalFormats.isEmpty else { return [] }
        var elements: [SwiftOfficeCore.XMLElement] = []
        for (idx, rule) in conditionalFormats.enumerated() where !rule.ranges.isEmpty {
            let sqref = SpreadsheetXML.formatSqref(rule.ranges)
            guard !sqref.isEmpty else { continue }
            let xmlType: String = switch rule.type {
            case .blanks: "containsBlanks"
            case .notBlanks: "notContainsBlanks"
            default: rule.type.rawValue
            }
            var attrs: [(String, String)] = [
                ("type", xmlType),
                ("priority", String(max(1, rule.priority > 0 ? rule.priority : (idx + 1))))
            ]
            if let ruleStyle = rule.style {
                let dxfId = try styles.dxfID(for: ruleStyle)
                attrs.append(("dxfId", String(dxfId)))
            }
            if let op = rule.operator { attrs.append(("operator", op.rawValue)) }
            if let txt = rule.text, !txt.isEmpty { attrs.append(("text", txt)) }
            if let rank = rule.rank { attrs.append(("rank", String(rank))) }
            if rule.percent { attrs.append(("percent", "1")) }
            if rule.type == .aboveAverage {
                if rule.bottom { attrs.append(("aboveAverage", "0")) }
            } else if rule.bottom {
                attrs.append(("bottom", "1"))
            }

            var ruleChildren: [SwiftOfficeCore.XMLElement] = []
            for f in rule.formulas where !f.isEmpty {
                let clean = f.hasPrefix("=") ? String(f.dropFirst()) : f
                ruleChildren.append(
                    SwiftOfficeCore.XMLElement("formula", text: ExcelNameNormalizer.qualifyFormulaForXML(clean))
                )
            }
            if ruleChildren.isEmpty, rule.type == .blanks || rule.type == .notBlanks {
                let firstCell = rule.ranges[0].normalized.start.description
                let expr = rule.type == .blanks
                    ? "LEN(TRIM(\(firstCell)))=0"
                    : "LEN(TRIM(\(firstCell)))>0"
                ruleChildren.append(SwiftOfficeCore.XMLElement("formula", text: expr))
            }
            if rule.type == .colorScale && rule.colorScaleColors.count >= 2 {
                let count = min(3, rule.colorScaleColors.count)
                var cfvos: [SwiftOfficeCore.XMLElement] = [
                    SwiftOfficeCore.XMLElement("cfvo", [("type", "min")])
                ]
                if count == 3 {
                    cfvos.append(SwiftOfficeCore.XMLElement("cfvo", [("type", "percentile"), ("val", "50")]))
                }
                cfvos.append(SwiftOfficeCore.XMLElement("cfvo", [("type", "max")]))
                var colors: [SwiftOfficeCore.XMLElement] = []
                for hex in rule.colorScaleColors.prefix(count) {
                    colors.append(SwiftOfficeCore.XMLElement("color", [("rgb", try SpreadsheetStyles.argb(hex))]))
                }
                ruleChildren.append(SwiftOfficeCore.XMLElement("colorScale", elements: cfvos + colors))
            }

            let cfRule = SwiftOfficeCore.XMLElement("cfRule", attrs, elements: ruleChildren)
            elements.append(SwiftOfficeCore.XMLElement("conditionalFormatting", [("sqref", sqref)], elements: [cfRule]))
        }
        return elements
    }

    func buildCommentsXML() -> SwiftOfficeCore.XMLDocument {
        var authorList: [String] = []
        var authorMap: [String: Int] = [:]
        let sortedAddrs = comments.keys.sorted()
        for addr in sortedAddrs {
            let author = comments[addr]?.author ?? ""
            if authorMap[author] == nil {
                authorMap[author] = authorList.count
                authorList.append(author)
            }
        }
        if authorList.isEmpty { authorList = [""] }
        let authorsNode = SwiftOfficeCore.XMLElement(
            "authors",
            elements: authorList.map { SwiftOfficeCore.XMLElement("author", text: $0) }
        )
        let commentNodes: [SwiftOfficeCore.XMLElement] = sortedAddrs.compactMap { addr in
            guard let item = comments[addr] else { return nil }
            let aid = authorMap[item.author] ?? 0
            let escaped = SpreadsheetXML.escape(item.text)
            let tAttrs: [(String, String)] = SpreadsheetXML.needsPreserveSpace(item.text)
                ? [("xml:space", "preserve")]
                : []
            let textNode = SwiftOfficeCore.XMLElement("text", elements: [
                SwiftOfficeCore.XMLElement("t", tAttrs, text: escaped)
            ])
            return SwiftOfficeCore.XMLElement(
                "comment",
                [("ref", addr.description), ("authorId", String(aid)), ("shapeId", "0")],
                elements: [textNode]
            )
        }
        let root = SwiftOfficeCore.XMLElement(
            "comments",
            [("xmlns", SpreadsheetXML.namespace)],
            elements: [authorsNode, SwiftOfficeCore.XMLElement("commentList", elements: commentNodes)]
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    func buildCommentsVML() -> String {
        var maxUsedID = 1024
        for frag in preservedNonNoteVMLFragments {
            var cursor = frag.startIndex
            while let r = frag.range(of: "_x0000_s", range: cursor..<frag.endIndex) {
                var end = r.upperBound
                while end < frag.endIndex, frag[end].isASCII && frag[end].isNumber {
                    end = frag.index(after: end)
                }
                if let parsed = Int(frag[r.upperBound..<end]), parsed > maxUsedID {
                    maxUsedID = parsed
                }
                cursor = end
            }
        }
        let preservedBlock = preservedNonNoteVMLFragments.joined()
        var shapes = preservedBlock
        let zBase = preservedNonNoteVMLFragments.count
        for (idx, addr) in comments.keys.sorted().enumerated() {
            let shapeID = maxUsedID + 1 + idx
            let row0 = max(0, addr.row - 1)
            let col0 = max(0, addr.column - 1)
            let anchorCol1 = min(CellAddress.maxColumn - 1, col0 + 1)
            let anchorCol2 = min(CellAddress.maxColumn - 1, col0 + 3)
            shapes += """
            <v:shape id="_x0000_s\(shapeID)" type="#_x0000_t202" \
            style="position:absolute;margin-left:59.25pt;margin-top:1.5pt;\
            width:108pt;height:59.25pt;z-index:\(zBase + idx + 1);visibility:hidden" \
            fillcolor="#ffffe1" o:insetmode="auto">\
            <v:fill color2="#ffffe1"/><v:shadow on="t" color="black" obscured="t"/>\
            <v:path o:connecttype="none"/><v:textbox style="mso-direction-alt:auto"><div style="text-align:left"/></v:textbox>\
            <x:ClientData ObjectType="Note"><x:MoveWithCells/><x:SizeWithCells/>\
            <x:Anchor>\(anchorCol1), 15, \(row0), 2, \(anchorCol2), 15, \(row0 + 4), 4</x:Anchor>\
            <x:AutoFill>False</x:AutoFill><x:Row>\(row0)</x:Row><x:Column>\(col0)</x:Column></x:ClientData></v:shape>
            """
        }
        let noteTypeDecl = comments.isEmpty ? "" : """
        <v:shapetype id="_x0000_t202" coordsize="21600,21600" o:spt="202" path="m,l,21600r21600,l21600,xe">\
        <v:stroke joinstyle="miter"/><v:path gradientshapeok="t" o:connecttype="rect"/></v:shapetype>
        """
        return """
        <xml xmlns:v="urn:schemas-microsoft-com:vml" \
        xmlns:o="urn:schemas-microsoft-com:office:office" \
        xmlns:x="urn:schemas-microsoft-com:office:excel">\
        <o:shapelayout v:ext="edit"><o:idmap v:ext="edit" data="1"/></o:shapelayout>\
        \(noteTypeDecl)\(shapes)</xml>
        """
    }

    func writeDrawingPart(
        drawingPart: String,
        package: inout OPCPackage,
        limits: SecurityLimits,
        nextMediaID: inout Int,
        nextChartID: inout Int
    ) throws -> SwiftOfficeCore.XMLDocument {
        var anchorNodes: [SwiftOfficeCore.XMLElement] = []
        let baseObjID = Self.maxPreservedCNvPrID(in: preservedDrawingAnchors) + 1
        for (idx, item) in drawings.enumerated() {
            let objectID = String(max(2, baseObjID) + idx)
            let objectElement: SwiftOfficeCore.XMLElement
            switch item.content {
            case .picture(let asset):
                objectElement = Self.buildPictureObjectElement(
                    item: item,
                    asset: asset,
                    index: idx,
                    objectID: objectID,
                    drawingPart: drawingPart,
                    package: &package,
                    limits: limits,
                    nextMediaID: &nextMediaID
                )
            case .chart(let chartModel):
                objectElement = try Self.buildChartObjectElement(
                    item: item,
                    chartModel: chartModel,
                    index: idx,
                    objectID: objectID,
                    drawingPart: drawingPart,
                    package: &package,
                    nextChartID: &nextChartID
                )
            }

            if item.isAbsoluteAnchor {
                let sz = item.size ?? SlideSize(width: .pt(240), height: .pt(160))
                let posNode = SwiftOfficeCore.XMLElement("xdr:pos", [
                    ("x", String(item.fromOffset.x.emu)),
                    ("y", String(item.fromOffset.y.emu))
                ])
                let extNode = SwiftOfficeCore.XMLElement("xdr:ext", [
                    ("cx", String(max(1, sz.width.emu))),
                    ("cy", String(max(1, sz.height.emu)))
                ])
                anchorNodes.append(SwiftOfficeCore.XMLElement("xdr:absoluteAnchor", elements: [
                    posNode, extNode, objectElement, SwiftOfficeCore.XMLElement("xdr:clientData")
                ]))
            } else if let to = item.to {
                let fromMarker = Self.buildAnchorMarker(
                    tag: "xdr:from", address: item.from, offset: item.fromOffset
                )
                let toMarker = Self.buildAnchorMarker(
                    tag: "xdr:to", address: to, offset: item.toOffset
                )
                anchorNodes.append(SwiftOfficeCore.XMLElement("xdr:twoCellAnchor", elements: [
                    fromMarker, toMarker, objectElement, SwiftOfficeCore.XMLElement("xdr:clientData")
                ]))
            } else {
                let fromMarker = Self.buildAnchorMarker(
                    tag: "xdr:from", address: item.from, offset: item.fromOffset
                )
                let sz = item.size ?? SlideSize(width: .pt(240), height: .pt(160))
                let extNode = SwiftOfficeCore.XMLElement("xdr:ext", [
                    ("cx", String(max(1, sz.width.emu))),
                    ("cy", String(max(1, sz.height.emu)))
                ])
                anchorNodes.append(SwiftOfficeCore.XMLElement("xdr:oneCellAnchor", elements: [
                    fromMarker, extNode, objectElement, SwiftOfficeCore.XMLElement("xdr:clientData")
                ]))
            }
        }
        for preserved in preservedDrawingAnchors {
            anchorNodes.append(Self.remapPreservedAnchor(preserved, drawingPart: drawingPart, package: &package))
        }
        let wsDr = SwiftOfficeCore.XMLElement(
            "xdr:wsDr",
            [
                ("xmlns:xdr", SpreadsheetXML.drawingNamespace),
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships)
            ],
            elements: anchorNodes
        )
        return SwiftOfficeCore.XMLDocument(root: wsDr)
    }

    private static func maxPreservedCNvPrID(in anchors: [PreservedDrawingAnchor]) -> Int {
        var maxID = 1
        func visit(_ el: SwiftOfficeCore.XMLElement) {
            if el.localName == "cNvPr", let id = el[attribute: "id"].flatMap(Int.init), id > maxID {
                maxID = id
            }
            for child in el.elementChildren { visit(child) }
        }
        for a in anchors { visit(a.element) }
        return maxID
    }

    private static func remapPreservedAnchor(
        _ preserved: PreservedDrawingAnchor,
        drawingPart: String,
        package: inout OPCPackage
    ) -> SwiftOfficeCore.XMLElement {
        guard !preserved.relationships.isEmpty else { return preserved.element }
        var idMap: [String: String] = [:]
        for rel in preserved.relationships {
            let target = rel.isExternal
                ? rel.resolvedTarget
                : OPCPackage.relativeTarget(to: rel.resolvedTarget, from: drawingPart)
            let newId = package.addRelationship(
                from: drawingPart,
                type: rel.type,
                target: target,
                isExternal: rel.isExternal
            )
            idMap[rel.oldId] = newId
        }
        func rewrite(_ el: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
            var copy = el
            for idx in copy.attributes.indices where copy.attributes[idx].name.hasPrefix("r:") {
                if let mapped = idMap[copy.attributes[idx].value] {
                    copy.attributes[idx].value = mapped
                }
            }
            copy.children = copy.children.map { child in
                if case .element(let childEl) = child {
                    return .element(rewrite(childEl))
                }
                return child
            }
            return copy
        }
        return rewrite(preserved.element)
    }

    private static func buildAnchorMarker(
        tag: String,
        address: CellAddress,
        offset: SlidePoint
    ) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(tag, elements: [
            SwiftOfficeCore.XMLElement("xdr:col", text: String(max(0, address.column - 1))),
            SwiftOfficeCore.XMLElement("xdr:colOff", text: String(offset.x.emu)),
            SwiftOfficeCore.XMLElement("xdr:row", text: String(max(0, address.row - 1))),
            SwiftOfficeCore.XMLElement("xdr:rowOff", text: String(offset.y.emu))
        ])
    }

    private static func buildPictureObjectElement(
        item: WorksheetDrawing,
        asset: ImageAsset,
        index: Int,
        objectID: String,
        drawingPart: String,
        package: inout OPCPackage,
        limits: SecurityLimits,
        nextMediaID: inout Int
    ) -> SwiftOfficeCore.XMLElement {
        let meta = try? asset.inspectMetadata(limits: limits)
        let fmt = asset.formatHint ?? meta?.format ?? .png
        let ext = fmt == .unknown ? "png" : fmt.fileExtension
        let mime = fmt == .unknown ? "image/png" : fmt.mimeType
        while package.hasPart("/xl/media/image\(nextMediaID).\(ext)") { nextMediaID += 1 }
        let mediaPath = "/xl/media/image\(nextMediaID).\(ext)"
        nextMediaID += 1
        package.setBinaryPart(mediaPath, defaultExtensionType: (ext, mime), data: asset.data)
        let imgRid = package.addRelationship(
            from: drawingPart,
            type: OPCRelationshipTypes.image,
            target: OPCPackage.relativeTarget(to: mediaPath, from: drawingPart)
        )
        var blipChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:blip", [("r:embed", imgRid)])
        ]
        if !item.crop.isZero {
            blipChildren.append(SwiftOfficeCore.XMLElement("a:srcRect", [
                ("l", String(Int((item.crop.leadingPercent * 1000).rounded()))),
                ("t", String(Int((item.crop.topPercent * 1000).rounded()))),
                ("r", String(Int((item.crop.trailingPercent * 1000).rounded()))),
                ("b", String(Int((item.crop.bottomPercent * 1000).rounded())))
            ]))
        }
        blipChildren.append(
            SwiftOfficeCore.XMLElement("a:stretch", elements: [SwiftOfficeCore.XMLElement("a:fillRect")])
        )
        var cNvAttrs: [(String, String)] = [
            ("id", objectID),
            ("name", item.name ?? "Picture \(index + 1)")
        ]
        if let alt = item.altText, !alt.isEmpty { cNvAttrs.append(("descr", alt)) }
        return SwiftOfficeCore.XMLElement("xdr:pic", elements: [
            SwiftOfficeCore.XMLElement("xdr:nvPicPr", elements: [
                SwiftOfficeCore.XMLElement("xdr:cNvPr", cNvAttrs),
                SwiftOfficeCore.XMLElement("xdr:cNvPicPr", elements: [
                    SwiftOfficeCore.XMLElement("a:picLocks", [("noChangeAspect", "1")])
                ])
            ]),
            SwiftOfficeCore.XMLElement("xdr:blipFill", elements: blipChildren),
            SwiftOfficeCore.XMLElement("xdr:spPr", elements: [
                SwiftOfficeCore.XMLElement(
                    "a:prstGeom",
                    [("prst", "rect")],
                    elements: [SwiftOfficeCore.XMLElement("a:avLst")]
                )
            ])
        ])
    }

    private static func buildChartObjectElement(
        item: WorksheetDrawing,
        chartModel: SlideChart,
        index: Int,
        objectID: String,
        drawingPart: String,
        package: inout OPCPackage,
        nextChartID: inout Int
    ) throws -> SwiftOfficeCore.XMLElement {
        while package.hasPart("/xl/charts/chart\(nextChartID).xml") { nextChartID += 1 }
        let chartPath = "/xl/charts/chart\(nextChartID).xml"
        nextChartID += 1
        let chartDoc: SwiftOfficeCore.XMLDocument
        if let preservedXML = item.chartXML, !item.isAuthored {
            chartDoc = SwiftOfficeCore.XMLDocument(root: preservedXML)
        } else {
            chartDoc = DrawingMLChartWriter.buildChartDocument(for: chartModel, workbookRelId: nil)
        }
        try package.setXMLPart(chartPath, contentType: OPCContentTypes.chart, document: chartDoc)
        let chartRid = package.addRelationship(
            from: drawingPart,
            type: OPCRelationshipTypes.chart,
            target: OPCPackage.relativeTarget(to: chartPath, from: drawingPart)
        )
        var cNvAttrs: [(String, String)] = [
            ("id", objectID),
            ("name", item.name ?? "Chart \(index + 1)")
        ]
        if let alt = item.altText, !alt.isEmpty { cNvAttrs.append(("descr", alt)) }
        return SwiftOfficeCore.XMLElement("xdr:graphicFrame", [("macro", "")], elements: [
            SwiftOfficeCore.XMLElement("xdr:nvGraphicFramePr", elements: [
                SwiftOfficeCore.XMLElement("xdr:cNvPr", cNvAttrs),
                SwiftOfficeCore.XMLElement("xdr:cNvGraphicFramePr")
            ]),
            SwiftOfficeCore.XMLElement("xdr:xfrm", elements: [
                SwiftOfficeCore.XMLElement("a:off", [("x", "0"), ("y", "0")]),
                SwiftOfficeCore.XMLElement("a:ext", [("cx", "0"), ("cy", "0")])
            ]),
            SwiftOfficeCore.XMLElement("a:graphic", elements: [
                SwiftOfficeCore.XMLElement("a:graphicData", [("uri", OPCNamespaces.chartML)], elements: [
                    SwiftOfficeCore.XMLElement("c:chart", [
                        ("xmlns:c", OPCNamespaces.chartML),
                        ("xmlns:r", OPCNamespaces.relationships),
                        ("r:id", chartRid)
                    ])
                ])
            ])
        ])
    }
}
