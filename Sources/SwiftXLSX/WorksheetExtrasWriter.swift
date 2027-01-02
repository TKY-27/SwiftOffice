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
            if dv.allowsBlank { attrs.append(("allowBlank", "1")) }
            if dv.showsInputMessage { attrs.append(("showInputMessage", "1")) }
            if dv.showsErrorMessage { attrs.append(("showErrorMessage", "1")) }
            if let et = dv.errorTitle, !et.isEmpty { attrs.append(("errorTitle", SpreadsheetXML.escapeAttribute(et))) }
            if let err = dv.error, !err.isEmpty { attrs.append(("error", SpreadsheetXML.escapeAttribute(err))) }
            if let pt = dv.promptTitle, !pt.isEmpty { attrs.append(("promptTitle", SpreadsheetXML.escapeAttribute(pt))) }
            if let pr = dv.prompt, !pr.isEmpty { attrs.append(("prompt", SpreadsheetXML.escapeAttribute(pr))) }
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

    func buildCommentsXML(appendingTo existing: SwiftOfficeCore.XMLDocument? = nil) -> SwiftOfficeCore.XMLDocument {
        var document = existing ?? SwiftOfficeCore.XMLDocument(root: SwiftOfficeCore.XMLElement(
            "comments", [("xmlns", SpreadsheetXML.namespace)],
            elements: [SwiftOfficeCore.XMLElement("authors"), SwiftOfficeCore.XMLElement("commentList")]
        ))
        if document.root.prefix != nil { document.root = document.root.withDefaultNamespace() }
        var authors = document.root.firstChild(localName: "authors") ?? SwiftOfficeCore.XMLElement("authors")
        var list = document.root.firstChild(localName: "commentList") ?? SwiftOfficeCore.XMLElement("commentList")
        var authorMap: [String: Int] = [:]
        let names = authors.children(localName: "author")
        for (index, name) in names.enumerated() { authorMap[name.textContent] = index }
        var nextID = names.count
        for addr in comments.keys.sorted() {
            guard let item = comments[addr] else { continue }
            let aid = authorMap[item.author] ?? nextID
            if aid == nextID {
                authorMap[item.author] = aid
                nextID += 1
                authors.append(SwiftOfficeCore.XMLElement("author", text: item.author))
            }
            let escaped = SpreadsheetXML.escape(item.text)
            let tAttrs: [(String, String)] = SpreadsheetXML.needsPreserveSpace(item.text)
                ? [("xml:space", "preserve")]
                : []
            let textNode = SwiftOfficeCore.XMLElement("text", elements: [
                SwiftOfficeCore.XMLElement("t", tAttrs, text: escaped)
            ])
            list.append(SwiftOfficeCore.XMLElement(
                "comment",
                [("ref", addr.description), ("authorId", String(aid)), ("shapeId", "0")],
                elements: [textNode]
            ))
        }
        document.root.mapElements {
            if $0.localName == "authors" { $0 = authors }
            if $0.localName == "commentList" { $0 = list }
        }
        return document
    }

    func buildCommentsVML(appendingTo existing: String? = nil) -> String {
        var usedIDs = [1024]
        for frag in existing.map({ [$0] }) ?? preservedNonNoteVMLFragments {
            var cursor = frag.startIndex
            while let r = frag.range(of: "_x0000_s", range: cursor..<frag.endIndex) {
                var end = r.upperBound
                while end < frag.endIndex, frag[end].isASCII && frag[end].isNumber {
                    end = frag.index(after: end)
                }
                if let parsed = Int(frag[r.upperBound..<end]) { usedIDs.append(parsed) }
                cursor = end
            }
        }
        let firstID = nextNumber(after: usedIDs)
        var shapes = existing == nil ? preservedNonNoteVMLFragments.joined() : ""
        let zBase = preservedNonNoteVMLFragments.count
        let namespaces = existing == nil ? "" : """
         xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" \
        xmlns:x="urn:schemas-microsoft-com:office:excel"
        """
        for (idx, addr) in comments.keys.sorted().enumerated() {
            let shapeID = firstID + idx
            let row0 = max(0, addr.row - 1)
            let col0 = max(0, addr.column - 1)
            // Excel refuses a box that reaches beyond the last row.
            let boxRow = min(row0, CellAddress.maxRow - 5), boxColumn = min(col0 + 1, CellAddress.maxColumn - 3)
            shapes += """
            <v:shape\(namespaces) id="_x0000_s\(shapeID)" type="#_x0000_t202" \
            style="position:absolute;margin-left:59.25pt;margin-top:1.5pt;\
            width:108pt;height:59.25pt;z-index:\(zBase + idx + 1);visibility:hidden" \
            fillcolor="#ffffe1" o:insetmode="auto">\
            <v:fill color2="#ffffe1"/><v:shadow on="t" color="black" obscured="t"/>\
            <v:path o:connecttype="none"/><v:textbox style="mso-direction-alt:auto"><div style="text-align:left"/></v:textbox>\
            <x:ClientData ObjectType="Note"><x:MoveWithCells/><x:SizeWithCells/>\
            <x:Anchor>\(boxColumn), 15, \(boxRow), 2, \(boxColumn + 2), 15, \(boxRow + 4), 4</x:Anchor>\
            <x:AutoFill>False</x:AutoFill><x:Row>\(row0)</x:Row><x:Column>\(col0)</x:Column></x:ClientData></v:shape>
            """
        }
        if let existing, let close = existing.range(of: "</xml>", options: .backwards) {
            return String(existing[..<close.lowerBound]) + shapes + String(existing[close.lowerBound...])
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
        paths: SpreadsheetPartPaths,
        drawingPart: String,
        package: inout OPCPackage,
        limits: SecurityLimits,
        nextMediaID: inout Int,
        nextChartID: inout Int,
        appendingTo existing: (root: SwiftOfficeCore.XMLElement, count: Int)? = nil
    ) throws -> SwiftOfficeCore.XMLDocument {
        var anchorNodes: [SwiftOfficeCore.XMLElement] = []
        let kept = existing?.root.elementChildren ?? preservedDrawingAnchors.map(\.element)
        let reserved = Self.preservedDrawingIDs(in: kept)
        var nextID = 2
        for idx in (existing?.count ?? 0)..<drawings.count {
            let item = drawings[idx]
            while reserved.contains(nextID) { nextID += 1 }
            let objectID = String(nextID)
            nextID += 1
            let objectElement: SwiftOfficeCore.XMLElement
            switch item.content {
            case .picture(let asset):
                objectElement = Self.buildPictureObjectElement(
                    paths: paths,
                    item: item,
                    // Excel refuses a workbook with a picture it cannot read, such as SVG data.
                    asset: item.isAuthored ? try asset.normalizedForEmbedding(limits: limits).asset : asset,
                    index: idx,
                    objectID: objectID,
                    drawingPart: drawingPart,
                    package: &package,
                    limits: limits,
                    nextMediaID: &nextMediaID
                )
            case .chart(let chartModel):
                objectElement = try Self.buildChartObjectElement(
                    paths: paths,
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
                let sz = item.size ?? OfficeSize(width: .pt(240), height: .pt(160))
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
                let sz = item.size ?? OfficeSize(width: .pt(240), height: .pt(160))
                let extNode = SwiftOfficeCore.XMLElement("xdr:ext", [
                    ("cx", String(max(1, sz.width.emu))),
                    ("cy", String(max(1, sz.height.emu)))
                ])
                anchorNodes.append(SwiftOfficeCore.XMLElement("xdr:oneCellAnchor", elements: [
                    fromMarker, extNode, objectElement, SwiftOfficeCore.XMLElement("xdr:clientData")
                ]))
            }
        }
        if var root = existing?.root {
            for var anchor in anchorNodes {
                anchor[attribute: "xmlns:xdr"] = SpreadsheetXML.drawingNamespace
                anchor[attribute: "xmlns:a"] = OPCNamespaces.drawingML
                anchor[attribute: "xmlns:r"] = OPCNamespaces.relationships
                root.append(anchor)
            }
            return SwiftOfficeCore.XMLDocument(root: root)
        }
        anchorNodes += preservedDrawingAnchors.map(\.element)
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

    private static func preservedDrawingIDs(in anchors: [SwiftOfficeCore.XMLElement]) -> Set<Int> {
        var ids = Set<Int>()
        func visit(_ el: SwiftOfficeCore.XMLElement) {
            if el.localName == "cNvPr", let id = el[attribute: "id"].flatMap(Int.init) {
                ids.insert(id)
            }
            for child in el.elementChildren { visit(child) }
        }
        for anchor in anchors { visit(anchor) }
        return ids
    }

    /// Relates `part` to the parts that preserved content uses, under the same names, so that the content stays as it is.
    /// A copy of a sheet gets copies of them: Excel refuses a workbook in which two sheets share a SmartArt.
    func relatePreserved(
        _ relationships: [PreservedPartRelationship], to part: String, isCopy: Bool, package: inout OPCPackage, limits: SecurityLimits
    ) throws {
        let source = home?.package ?? package
        var copies: [String: String] = [:]
        var written = Set<String>()
        for var link in relationships where written.insert(link.oldId).inserted {
            if isCopy, let old = link.part, !link.type.hasSuffix("/hyperlink") {
                guard source.hasPart(old) else { continue }
                let isShared = link.type.hasSuffix("/image") && package.partData(old) == source.partData(old)
                if !isShared { link.part = try package.copyPart(old, of: source, copies: &copies, limits: limits) }
            }
            _ = package.addRelationship(
                from: part, type: link.type, target: link.target(from: part), isExternal: link.isExternal, preferredId: link.oldId
            )
        }
    }

    private static func buildAnchorMarker(
        tag: String,
        address: CellAddress,
        offset: OfficePoint
    ) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(tag, elements: [
            SwiftOfficeCore.XMLElement("xdr:col", text: String(max(0, address.column - 1))),
            SwiftOfficeCore.XMLElement("xdr:colOff", text: String(offset.x.emu)),
            SwiftOfficeCore.XMLElement("xdr:row", text: String(max(0, address.row - 1))),
            SwiftOfficeCore.XMLElement("xdr:rowOff", text: String(offset.y.emu))
        ])
    }

    private static func buildPictureObjectElement(
        paths: SpreadsheetPartPaths,
        item: WorksheetDrawing,
        asset: ImageAsset,
        index: Int,
        objectID: String,
        drawingPart: String,
        package: inout OPCPackage,
        limits: SecurityLimits,
        nextMediaID: inout Int
    ) -> SwiftOfficeCore.XMLElement {
        let meta = try? asset.metadata(limits: limits)
        let fmt = meta?.format ?? asset.formatHint ?? .png
        let ext = fmt == .unknown ? "png" : fmt.fileExtension
        let mime = fmt == .unknown ? "image/png" : fmt.mimeType
        while paths.contains("/xl/media/image\(nextMediaID).\(ext)") || package.hasPart("/xl/media/image\(nextMediaID).\(ext)") {
            nextMediaID += 1
        }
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
        if !item.isAuthored { blipChildren[0][attribute: "cstate"] = item.compressionState }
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
        return SwiftOfficeCore.XMLElement("xdr:pic", elements: [
            SwiftOfficeCore.XMLElement("xdr:nvPicPr", elements: [
                item.drawingProperties(id: objectID, fallback: "Picture \(index + 1)"),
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
        paths: SpreadsheetPartPaths,
        item: WorksheetDrawing,
        chartModel: OfficeChart,
        index: Int,
        objectID: String,
        drawingPart: String,
        package: inout OPCPackage,
        nextChartID: inout Int
    ) throws -> SwiftOfficeCore.XMLElement {
        while paths.contains("/xl/charts/chart\(nextChartID).xml") || package.hasPart("/xl/charts/chart\(nextChartID).xml") {
            nextChartID += 1
        }
        let chartPath = "/xl/charts/chart\(nextChartID).xml"
        nextChartID += 1
        let chartDoc: SwiftOfficeCore.XMLDocument
        if let preservedXML = item.chartXML {
            chartDoc = SwiftOfficeCore.XMLDocument(root: preservedXML)
        } else {
            chartDoc = SwiftOfficeCore.XMLDocument(root: chartModel.literalPart)
        }
        try package.setXMLPart(chartPath, contentType: OPCContentTypes.chart, document: chartDoc)
        let chartRid = package.addRelationship(
            from: drawingPart,
            type: OPCRelationshipTypes.chart,
            target: OPCPackage.relativeTarget(to: chartPath, from: drawingPart)
        )
        return SwiftOfficeCore.XMLElement("xdr:graphicFrame", [("macro", "")], elements: [
            SwiftOfficeCore.XMLElement("xdr:nvGraphicFramePr", elements: [
                item.drawingProperties(id: objectID, fallback: "Chart \(index + 1)"),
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

private extension WorksheetDrawing {
    func drawingProperties(id: String, fallback: String) -> SwiftOfficeCore.XMLElement {
        var element = nonVisualProperties?.element ?? SwiftOfficeCore.XMLElement("xdr:cNvPr")
        element[attribute: "id"] = id
        element[attribute: "name"] = name ?? fallback
        element[attribute: "descr"] = altText
        return element
    }
}

extension ConditionalFormatRule {
    var xmlType: String {
        switch type {
        case .blanks: "containsBlanks"
        case .notBlanks: "notContainsBlanks"
        default: type.rawValue
        }
    }

    /// Without the type and the number of the style. Each attribute stands only where the type has a use for it.
    func xmlAttributes(isExtended: Bool) -> [(String, String)] {
        var attrs: [(String, String)] = [("priority", String(max(1, priority)))]
        if stopsIfTrue { attrs.append(("stopIfTrue", "1")) }
        let details = details?.attributes ?? [:]
        switch type {
        case .cellIs: if let name = self.operator?.rawValue { attrs.append(("operator", name)) }
        case .containsText, .notContainsText, .beginsWith, .endsWith:
            // Only the main part has operators for text.
            if !isExtended { attrs.append(("operator", type == .notContainsText ? "notContains" : type.rawValue)) }
            if let text, !text.isEmpty { attrs.append(("text", text)) }
        case .top10:
            if let rank { attrs.append(("rank", String(rank))) }
            if isPercent { attrs.append(("percent", "1")) }
            if isBottom { attrs.append(("bottom", "1")) }
        case .aboveAverage:
            if isBottom { attrs.append(("aboveAverage", "0")) }
            for name in ["stdDev", "equalAverage"] { if let value = details[name] { attrs.append((name, value)) } }
        case .timePeriod: attrs.append(("timePeriod", details["timePeriod"] ?? "today"))
        default: break
        }
        return attrs
    }

    var xmlFormulas: [String] {
        let own = formulas.filter { !$0.isEmpty }.map {
            ExcelNameNormalizer.qualifyFormulaForXML($0.hasPrefix("=") ? String($0.dropFirst()) : $0)
        }
        return own.isEmpty ? standardFormula.map { [$0] } ?? [] : own
    }

    /// In the extension, all elements have its prefix, and the values are elements.
    func colorScaleElement(isExtended: Bool) throws -> SwiftOfficeCore.XMLElement {
        let prefix = isExtended ? "x14:" : ""
        let cfvos = usedColorScaleStops.map { stop -> SwiftOfficeCore.XMLElement in
            let value = isExtended ? nil : stop.value
            let formula = isExtended ? stop.value.map { SwiftOfficeCore.XMLElement("xm:f", text: $0) } : nil
            return SwiftOfficeCore.XMLElement(
                prefix + "cfvo", [("type", stop.kind.rawValue)] + (value.map { [("val", $0)] } ?? []), elements: formula.map { [$0] } ?? []
            )
        }
        let colors = try colorScaleColors.prefix(3).map {
            SwiftOfficeCore.XMLElement(prefix + "color", [("rgb", try SpreadsheetStyles.argb($0))])
        }
        return SwiftOfficeCore.XMLElement(prefix + "colorScale", elements: cfvos + colors)
    }
}
