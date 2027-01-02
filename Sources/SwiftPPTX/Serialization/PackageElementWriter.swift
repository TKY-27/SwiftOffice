import SwiftOfficeRender
import SwiftOfficeCore
import Foundation

// MARK: - Slide Elements Serialization (Shapes, Pictures, Audio/Video Media, Tables, Charts)

extension PackageSerializer {
    mutating func serializePlaceholderConvenienceShape(
        id: Int,
        name: String,
        placeholder: PlaceholderDescriptor,
        frame: OfficeFrame?,
        plainText: String,
        suppressBullets: Bool,
        slidePartPath: String
    ) -> SwiftOfficeCore.XMLElement {
        let isTitle = placeholder.isTitle
        let body = TextBody.placeholder(plainText, isTitle: isTitle, suppressesBullets: suppressBullets)
        guard let frame else {
            let cNvPr = buildNonVisualDrawingProps(
                id: id, name: name, altText: nil, isDecorative: false,
                hyperlink: nil, partPath: slidePartPath
            )
            let cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [
                SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])
            ])
            let nvPr = SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [serializePlaceholder(placeholder)])
            let paragraphs = body.paragraphs.map { serializeParagraph($0, partPath: slidePartPath) }
            let txBody = SwiftOfficeCore.XMLElement("p:txBody", [], elements: [
                SwiftOfficeCore.XMLElement("a:bodyPr"),
                SwiftOfficeCore.XMLElement("a:lstStyle")
            ] + paragraphs)
            return SwiftOfficeCore.XMLElement("p:sp", [], elements: [
                SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [cNvPr, cNvSpPr, nvPr]),
                SwiftOfficeCore.XMLElement("p:spPr"),
                txBody
            ])
        }

        let box = TextBox(body, frame: frame, fill: .none, name: name, placeholder: placeholder)
        return (try? serializeTextBox(box, id: id, slidePartPath: slidePartPath)) ?? SwiftOfficeCore.XMLElement("p:sp")
    }

    mutating func serializeElement(
        _ element: PageElement,
        idAllocator: inout SlideShapeIDAllocator,
        slidePartPath: String,
        sourceSlidePartPath: String?,
        groupDepth: Int = 0
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        var node = try serializeContent(
            element, idAllocator: &idAllocator, slidePartPath: slidePartPath, sourceSlidePartPath: sourceSlidePartPath,
            groupDepth: groupDepth
        )
        if element.isHidden { Self.hide(&node) }
        return node
    }

    private static func hide(_ node: inout SwiftOfficeCore.XMLElement) {
        guard case .element(var properties)? = node.children.first,
              let index = properties.children.firstIndex(where: { child in
                  if case .element(let inner) = child { inner.localName == "cNvPr" } else { false }
              }), case .element(var named) = properties.children[index] else { return }
        named[attribute: "hidden"] = "1"
        properties.children[index] = .element(named)
        node.children[0] = .element(properties)
    }

    private mutating func serializeContent(
        _ element: PageElement,
        idAllocator: inout SlideShapeIDAllocator,
        slidePartPath: String,
        sourceSlidePartPath: String?,
        groupDepth: Int
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        switch element {
        case .textBox(let tb):
            let id = idAllocator.allocate(preferred: tb.shapeID)
            return try serializeTextBox(tb, id: id, slidePartPath: slidePartPath)

        case .shape(let shape):
            let id = idAllocator.allocate(preferred: shape.shapeID)
            return try serializeAutoShape(shape, id: id, slidePartPath: slidePartPath)

        case .picture(let pic):
            let id = idAllocator.allocate(preferred: pic.shapeID)
            return try serializePicture(pic, id: id, slidePartPath: slidePartPath)

        case .connector(let cxn):
            let id = idAllocator.allocate(preferred: cxn.shapeID)
            return serializeConnector(cxn, id: id)

        case .table(let tbl):
            let id = idAllocator.allocate(preferred: tbl.shapeID)
            return try serializeTable(tbl, id: id, slidePartPath: slidePartPath)

        case .chart(let chartEl):
            let id = idAllocator.allocate(preferred: chartEl.shapeID)
            return try serializeChart(chartEl, id: id, slidePartPath: slidePartPath)

        case .group(let grp):
            let nextDepth = groupDepth + 1
            if nextDepth > options.limits.maxXMLDepth {
                throw .limitExceeded(
                    "Nested ShapeGroup depth (\(nextDepth)) exceeds limit of \(options.limits.maxXMLDepth)."
                )
            }
            let groupId = idAllocator.allocate(preferred: grp.shapeID)
            return try serializeGroup(
                grp, id: groupId, idAllocator: &idAllocator,
                slidePartPath: slidePartPath, sourceSlidePartPath: sourceSlidePartPath,
                groupDepth: nextDepth
            )

        case .preserved(let preserved):
            return try serializePreservedElement(
                preserved, idAllocator: &idAllocator,
                slidePartPath: slidePartPath, sourceSlidePartPath: sourceSlidePartPath
            )
        }
    }

    mutating func serializeFill(
        _ fill: OfficeFillStyle,
        partPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        if case .picture(let asset, let crop, let opacity) = fill {
            let cached = try embedImage(asset)
            let relId = addContentRelationship(
                from: partPath, type: OPCRelationshipTypes.image,
                target: OPCPackage.relativeTarget(to: cached.partPath, from: partPath)
            )
            var children: [SwiftOfficeCore.XMLElement] = [SwiftOfficeCore.XMLElement(
                "a:blip", [("r:embed", relId)],
                elements: opacity < 100
                    ? [SwiftOfficeCore.XMLElement("a:alphaModFix", [("amt", String(clampedInt(opacity * 1_000, min: 0, max: 100_000)))])]
                    : []
            )]
            if !crop.isZero {
                children.append(SwiftOfficeCore.XMLElement("a:srcRect", [
                    ("l", String(Int((crop.leadingPercent * 1_000.0).rounded()))),
                    ("t", String(Int((crop.topPercent * 1_000.0).rounded()))),
                    ("r", String(Int((crop.trailingPercent * 1_000.0).rounded()))),
                    ("b", String(Int((crop.bottomPercent * 1_000.0).rounded())))
                ]))
            }
            children.append(SwiftOfficeCore.XMLElement("a:stretch", [], elements: [SwiftOfficeCore.XMLElement("a:fillRect")]))
            return SwiftOfficeCore.XMLElement("a:blipFill", [("dpi", "0"), ("rotWithShape", "1")], elements: children)
        }
        return DrawingMLXML.fill(fill)
    }

    private mutating func serializeTextBox(
        _ tb: TextBox,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cNvPr = buildNonVisualDrawingProps(
            id: id, name: tb.name ?? "TextBox \(id)", altText: tb.altText,
            isDecorative: false, hyperlink: tb.hyperlink, partPath: slidePartPath
        )

        let cNvSpPr: SwiftOfficeCore.XMLElement
        let nvPr: SwiftOfficeCore.XMLElement
        if let ph = tb.placeholder {
            cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])])
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [serializePlaceholder(ph)])
        } else {
            cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr", [("txBox", "1")])
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr")
        }

        let inheritsPlaceholderXfrm = tb.placeholder != nil && tb.frame == .zero && tb.rotation == 0
        var spPrChildren: [SwiftOfficeCore.XMLElement] = []
        if !inheritsPlaceholderXfrm {
            spPrChildren.append(buildTransform2D(frame: tb.frame, rotation: tb.rotation))
            spPrChildren.append(
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", "rect")], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
            )
            spPrChildren.append(try serializeFill(tb.fill, partPath: slidePartPath))
        } else if tb.fill != .none {
            spPrChildren.append(try serializeFill(tb.fill, partPath: slidePartPath))
        }
        if let stroke = tb.stroke {
            spPrChildren.append(DrawingMLXML.line(stroke))
        }

        return SwiftOfficeCore.XMLElement("p:sp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [cNvPr, cNvSpPr, nvPr]),
            SwiftOfficeCore.XMLElement("p:spPr", [], elements: spPrChildren)
        ] + Self.style(of: tb.text) + [serializeTextBody(tb.text, tagName: "p:txBody", partPath: slidePartPath)])
    }

    private mutating func serializeAutoShape(
        _ shape: AutoShape,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cNvPr = buildNonVisualDrawingProps(
            id: id, name: shape.name ?? "Shape \(id)", altText: shape.altText,
            isDecorative: shape.isDecorative, hyperlink: shape.hyperlink, partPath: slidePartPath
        )

        let cNvSpPr: SwiftOfficeCore.XMLElement
        let nvPr: SwiftOfficeCore.XMLElement
        if let ph = shape.placeholder {
            cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr", [], elements: [SwiftOfficeCore.XMLElement("a:spLocks", [("noGrp", "1")])])
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr", [], elements: [serializePlaceholder(ph)])
        } else {
            cNvSpPr = SwiftOfficeCore.XMLElement("p:cNvSpPr")
            nvPr = SwiftOfficeCore.XMLElement("p:nvPr")
        }

        let geomName = shape.geometry.ooxmlName.isEmpty ? "rect" : shape.geometry.ooxmlName
        let geomElement = Self.buildShapeGeometryElement(for: shape, geomName: geomName)

        let inheritsPlaceholderXfrm = shape.placeholder != nil && shape.frame == .zero
            && shape.rotation == 0 && !shape.isFlippedHorizontally && !shape.isFlippedVertically

        var spPrChildren: [SwiftOfficeCore.XMLElement] = []
        if !inheritsPlaceholderXfrm {
            spPrChildren.append(buildTransform2D(
                frame: shape.frame, rotation: shape.rotation,
                flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically
            ))
            spPrChildren.append(geomElement)
            spPrChildren.append(try serializeFill(shape.fill, partPath: slidePartPath))
        } else {
            if shape.customGeometry != nil || geomName != "rect" || !shape.adjustments.isEmpty {
                spPrChildren.append(geomElement)
            }
            if shape.fill != .none {
                spPrChildren.append(try serializeFill(shape.fill, partPath: slidePartPath))
            }
        }
        if let stroke = shape.stroke { spPrChildren.append(DrawingMLXML.line(stroke)) }
        if let shadow = shape.shadow {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:effectLst", [], elements: [DrawingMLXML.outerShadow(shadow)]))
        }

        let txBodyElement: SwiftOfficeCore.XMLElement = if let body = shape.text {
            serializeTextBody(body, tagName: "p:txBody", partPath: slidePartPath)
        } else {
            SwiftOfficeCore.XMLElement("p:txBody", [], elements: [
                SwiftOfficeCore.XMLElement("a:bodyPr", [("rtlCol", "0"), ("anchor", "ctr")]),
                SwiftOfficeCore.XMLElement("a:lstStyle"),
                SwiftOfficeCore.XMLElement("a:p", [], elements: [
                    SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
                ])
            ])
        }

        return SwiftOfficeCore.XMLElement("p:sp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvSpPr", [], elements: [cNvPr, cNvSpPr, nvPr]),
            SwiftOfficeCore.XMLElement("p:spPr", [], elements: spPrChildren)
        ] + Self.style(of: shape.text) + [txBodyElement])
    }

    /// The part of the style of a shape that formats its text. Fill, line and effects are written on their own.
    private static func style(of body: TextBody?) -> [SwiftOfficeCore.XMLElement] {
        guard let style = body?.shapeStyle else { return [] }
        let references = ["a:lnRef", "a:fillRef", "a:effectRef"].map { SwiftOfficeCore.XMLElement($0, [("idx", "0")]) }
        var font = SwiftOfficeCore.XMLElement("a:fontRef", [("idx", style.fonts.latin == "+mj-lt" ? "major" : "minor")])
        if let color = style.color { font.append(DrawingMLXML.color(color)) }
        return [SwiftOfficeCore.XMLElement("p:style", [], elements: references + [font])]
    }

    private static func buildShapeGeometryElement(
        for shape: AutoShape,
        geomName: String
    ) -> SwiftOfficeCore.XMLElement {
        if var customGeom = shape.customGeometry {
            if !shape.adjustments.isEmpty {
                var merged = customGeom.adjustValues
                for key in shape.adjustments.keys.sorted() {
                    if let val = shape.adjustments[key] {
                        if let idx = merged.firstIndex(where: { $0.name == key }) {
                            merged[idx] = GeometryGuide(name: key, formula: "val \(val)")
                        } else {
                            merged.append(GeometryGuide(name: key, formula: "val \(val)"))
                        }
                    }
                }
                customGeom.adjustValues = merged
            }
            return customGeom.toXMLElement(namespacePrefix: "a")
        }
        let avElements = shape.adjustments.keys.sorted().compactMap { key -> SwiftOfficeCore.XMLElement? in
            shape.adjustments[key].map { SwiftOfficeCore.XMLElement("a:gd", [("name", key), ("fmla", "val \($0)")]) }
        }
        return SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", geomName)], elements: [
            SwiftOfficeCore.XMLElement("a:avLst", [], elements: avElements)
        ])
    }

    private mutating func serializePicture(
        _ picture: Picture,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cached = try embedImage(picture.image)
        let metadata = cached.metadata
        let inheritsPlaceholderXfrm = picture.placeholder != nil
            && picture.frame == .zero && picture.rotation == 0

        let (placedFrame, computedCrop): (OfficeFrame, ImageCrop)
        if inheritsPlaceholderXfrm {
            (placedFrame, computedCrop) = (.zero, picture.crop)
        } else {
            let orientedSize = (5...8).contains(metadata.exifOrientation)
                ? (width: metadata.pixelHeight, height: metadata.pixelWidth)
                : (width: metadata.pixelWidth, height: metadata.pixelHeight)
            (placedFrame, computedCrop) = ImageAsset.computePlacement(
                imageSize: orientedSize, dpi: (x: metadata.dpiX, y: metadata.dpiY),
                targetFrame: picture.frame, placement: picture.placement, manualCrop: picture.crop
            )
        }

        let embedRelId = addContentRelationship(
            from: slidePartPath, type: OPCRelationshipTypes.image,
            target: OPCPackage.relativeTarget(to: cached.partPath, from: slidePartPath)
        )

        let mediaClickAction = (picture.media?.hasMediaClickAction == true) && (picture.hyperlink == nil)
        let cNvPr = buildNonVisualDrawingProps(
            id: id, name: picture.name ?? "Picture \(id)", altText: picture.altText,
            isDecorative: picture.isDecorative, hyperlink: picture.hyperlink,
            partPath: slidePartPath, mediaClickAction: mediaClickAction
        )

        var nvPrChildren: [SwiftOfficeCore.XMLElement] = []
        if let ph = picture.placeholder {
            nvPrChildren.append(serializePlaceholder(ph))
        }
        if let media = picture.media {
            appendPictureMediaNodes(media, slidePartPath: slidePartPath, into: &nvPrChildren)
        }
        let nvPr = SwiftOfficeCore.XMLElement("p:nvPr", [], elements: nvPrChildren)

        let blipFillChildren = Self.buildPictureBlipFillChildren(
            embedRelId: embedRelId, opacityPercent: picture.opacityPercent, crop: computedCrop
        )
        let spPrChildren = Self.buildPictureShapeProps(
            picture: picture, placedFrame: placedFrame, inheritsPlaceholderXfrm: inheritsPlaceholderXfrm
        )

        return SwiftOfficeCore.XMLElement("p:pic", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvPicPr", [], elements: [
                cNvPr,
                SwiftOfficeCore.XMLElement("p:cNvPicPr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:picLocks", [("noChangeAspect", "1")])
                ]),
                nvPr
            ]),
            SwiftOfficeCore.XMLElement("p:blipFill", [], elements: blipFillChildren),
            SwiftOfficeCore.XMLElement("p:spPr", [], elements: spPrChildren)
        ])
    }

    private mutating func appendPictureMediaNodes(
        _ media: PictureMedia,
        slidePartPath: String,
        into nvPrChildren: inout [SwiftOfficeCore.XMLElement]
    ) {
        let stdRelType = (media.kind == .audio) ? Self.audioRelType : Self.videoRelType
        let stdTag = (media.kind == .audio) ? "a:audioFile" : "a:videoFile"

        if let bytes = media.data, !bytes.isEmpty {
            let mediaPartPath = embedMediaBinary(
                data: bytes,
                suggestedFileName: media.suggestedFileName,
                contentType: media.contentType,
                kind: media.kind
            )
            let relTarget = OPCPackage.relativeTarget(to: mediaPartPath, from: slidePartPath)
            if media.hasStandardMediaTag {
                let stdRelId = addContentRelationship(from: slidePartPath, type: stdRelType, target: relTarget)
                nvPrChildren.append(SwiftOfficeCore.XMLElement(stdTag, [("r:link", stdRelId)]))
            }
            if media.hasP14MediaExtension || !media.hasStandardMediaTag {
                let p14RelId = addContentRelationship(
                    from: slidePartPath, type: Self.office2007MediaRelType, target: relTarget
                )
                nvPrChildren.append(Self.buildP14MediaExtension(attrName: "r:embed", relId: p14RelId))
            }
        } else if let externalURL = media.externalTarget, !externalURL.isEmpty {
            if media.hasStandardMediaTag || !media.hasP14MediaExtension {
                let stdRelId = addContentRelationship(
                    from: slidePartPath, type: stdRelType, target: externalURL, isExternal: true
                )
                nvPrChildren.append(SwiftOfficeCore.XMLElement(stdTag, [("r:link", stdRelId)]))
            }
            if media.hasP14MediaExtension {
                let p14RelId = addContentRelationship(
                    from: slidePartPath, type: Self.office2007MediaRelType, target: externalURL, isExternal: true
                )
                nvPrChildren.append(Self.buildP14MediaExtension(attrName: "r:link", relId: p14RelId))
            }
        }
    }

    private static func buildP14MediaExtension(attrName: String, relId: String) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("p:extLst", [], elements: [
            SwiftOfficeCore.XMLElement("p:ext", [("uri", p14MediaExtURI)], elements: [
                SwiftOfficeCore.XMLElement(
                    "p14:media",
                    [("xmlns:p14", OPCNamespaces.p14), (attrName, relId)]
                )
            ])
        ])
    }

    private static func buildPictureBlipFillChildren(
        embedRelId: String,
        opacityPercent: Double,
        crop: ImageCrop
    ) -> [SwiftOfficeCore.XMLElement] {
        var blipChildren: [SwiftOfficeCore.XMLElement] = []
        if opacityPercent < 100 {
            let amt = clampedInt(opacityPercent * 1_000.0, min: 0, max: 100_000)
            blipChildren.append(SwiftOfficeCore.XMLElement("a:alphaModFix", [("amt", String(amt))]))
        }
        var children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:blip", [("r:embed", embedRelId)], elements: blipChildren)
        ]
        if !crop.isZero {
            var cropAttrs: [(String, String)] = []
            let l = Int((crop.leadingPercent * 1_000.0).rounded())
            let t = Int((crop.topPercent * 1_000.0).rounded())
            let r = Int((crop.trailingPercent * 1_000.0).rounded())
            let b = Int((crop.bottomPercent * 1_000.0).rounded())
            if l != 0 { cropAttrs.append(("l", String(l))) }
            if t != 0 { cropAttrs.append(("t", String(t))) }
            if r != 0 { cropAttrs.append(("r", String(r))) }
            if b != 0 { cropAttrs.append(("b", String(b))) }
            if !cropAttrs.isEmpty { children.append(SwiftOfficeCore.XMLElement("a:srcRect", cropAttrs)) }
        }
        children.append(SwiftOfficeCore.XMLElement("a:stretch", [], elements: [SwiftOfficeCore.XMLElement("a:fillRect")]))
        return children
    }

    private static func buildPictureShapeProps(
        picture: Picture,
        placedFrame: OfficeFrame,
        inheritsPlaceholderXfrm: Bool
    ) -> [SwiftOfficeCore.XMLElement] {
        let maskGeom = picture.maskGeometry.ooxmlName.isEmpty ? "rect" : picture.maskGeometry.ooxmlName
        var spPrChildren: [SwiftOfficeCore.XMLElement] = []
        if !inheritsPlaceholderXfrm {
            spPrChildren.append(BaseTransformBuilder.build(frame: placedFrame, rotation: picture.rotation))
            spPrChildren.append(
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", maskGeom)], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
            )
        } else if maskGeom != "rect" {
            spPrChildren.append(
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", maskGeom)], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
            )
        }
        if let stroke = picture.stroke { spPrChildren.append(DrawingMLXML.line(stroke)) }
        if let shadow = picture.shadow {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:effectLst", [], elements: [DrawingMLXML.outerShadow(shadow)]))
        }
        return spPrChildren
    }

    private enum BaseTransformBuilder {
        static func build(frame: OfficeFrame, rotation: Double) -> SwiftOfficeCore.XMLElement {
            var attrs: [(String, String)] = []
            if RotationAngle.degrees(rotation).units != 0 {
                attrs.append(("rot", String(RotationAngle.degrees(rotation).units)))
            }
            return SwiftOfficeCore.XMLElement("a:xfrm", attrs, elements: [
                SwiftOfficeCore.XMLElement("a:off", [("x", String(frame.x.emu)), ("y", String(frame.y.emu))]),
                SwiftOfficeCore.XMLElement(
                    "a:ext",
                    [("cx", String(max(0, frame.width.emu))), ("cy", String(max(0, frame.height.emu)))]
                )
            ])
        }
    }

    private func serializeConnector(_ cxn: Connector, id: Int) -> SwiftOfficeCore.XMLElement {
        let geom = cxn.geometry.ooxmlName.isEmpty ? "line" : cxn.geometry.ooxmlName
        let avElements = cxn.adjustments.keys.sorted().compactMap { key -> SwiftOfficeCore.XMLElement? in
            cxn.adjustments[key].map { SwiftOfficeCore.XMLElement("a:gd", [("name", key), ("fmla", "val \($0)")]) }
        }
        return SwiftOfficeCore.XMLElement("p:cxnSp", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvCxnSpPr", [], elements: [
                SwiftOfficeCore.XMLElement("p:cNvPr", [("id", String(id)), ("name", cxn.name ?? "Connector \(id)")]),
                SwiftOfficeCore.XMLElement("p:cNvCxnSpPr"),
                SwiftOfficeCore.XMLElement("p:nvPr")
            ]),
            SwiftOfficeCore.XMLElement("p:spPr", [], elements: [
                buildTransform2D(
                    frame: cxn.frame, rotation: cxn.rotation,
                    flipH: cxn.isFlippedHorizontally, flipV: cxn.isFlippedVertically
                ),
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", geom)], elements: [
                    SwiftOfficeCore.XMLElement("a:avLst", [], elements: avElements)
                ]),
                DrawingMLXML.line(cxn.stroke)
            ])
        ])
    }

    private mutating func serializeGroup(
        _ group: ShapeGroup,
        id: Int,
        idAllocator: inout SlideShapeIDAllocator,
        slidePartPath: String,
        sourceSlidePartPath: String?,
        groupDepth: Int
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cNvPr = buildNonVisualDrawingProps(
            id: id, name: group.name ?? "Group \(id)", altText: group.altText,
            isDecorative: false, hyperlink: nil, partPath: slidePartPath
        )

        let childSpace = group.childCoordinateFrame ?? group.frame
        var xfrmAttrs: [(String, String)] = []
        let rotation = RotationAngle.degrees(group.rotation).units
        if rotation != 0 { xfrmAttrs.append(("rot", String(rotation))) }
        if group.isFlippedHorizontally { xfrmAttrs.append(("flipH", "1")) }
        if group.isFlippedVertically { xfrmAttrs.append(("flipV", "1")) }

        let xfrm = SwiftOfficeCore.XMLElement("a:xfrm", xfrmAttrs, elements: [
            SwiftOfficeCore.XMLElement("a:off", [("x", String(group.frame.x.emu)), ("y", String(group.frame.y.emu))]),
            SwiftOfficeCore.XMLElement(
                "a:ext",
                [("cx", String(max(0, group.frame.width.emu))), ("cy", String(max(0, group.frame.height.emu)))]
            ),
            SwiftOfficeCore.XMLElement("a:chOff", [("x", String(childSpace.x.emu)), ("y", String(childSpace.y.emu))]),
            SwiftOfficeCore.XMLElement(
                "a:chExt",
                [("cx", String(max(0, childSpace.width.emu))), ("cy", String(max(0, childSpace.height.emu)))]
            )
        ])

        var children: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("p:nvGrpSpPr", [], elements: [
                cNvPr, SwiftOfficeCore.XMLElement("p:cNvGrpSpPr"), SwiftOfficeCore.XMLElement("p:nvPr")
            ]),
            SwiftOfficeCore.XMLElement("p:grpSpPr", [], elements: [xfrm])
        ]

        for child in group.elements {
            children.append(
                try serializeElement(
                    child, idAllocator: &idAllocator,
                    slidePartPath: slidePartPath, sourceSlidePartPath: sourceSlidePartPath,
                    groupDepth: groupDepth
                )
            )
        }
        return SwiftOfficeCore.XMLElement("p:grpSp", [], elements: children)
    }
}

// MARK: - Table, Chart and Preserved Element Serialization

extension PackageSerializer {
    private mutating func serializeTable(
        _ tableElement: SlideTableElement,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let table = tableElement.table
        let columnLimit = 1_024
        let columns = ResolvedTableGrid.columnCount(of: table, maxColumns: columnLimit + 1)
        guard columns <= columnLimit else {
            throw .limitExceeded("PowerPoint table \(id) exceeds the supported limit of \(columnLimit) columns.")
        }
        guard table.rows.count <= options.limits.maxXMLNodeCount / max(1, columns) else {
            throw .limitExceeded("PowerPoint table \(id) exceeds the XML node limit.")
        }
        let cNvPr = buildNonVisualDrawingProps(
            id: id, name: tableElement.name ?? "Table \(id)", altText: tableElement.altText,
            isDecorative: false, hyperlink: nil, partPath: slidePartPath
        )

        let gridModel = ResolvedTableGrid(table: table, maxColumns: columnLimit)
        let resolvedWidths = Self.resolveTableColumnWidths(tableElement: tableElement, inferredCols: max(1, gridModel.colCount))
        let colCount = resolvedWidths.count
        let rowCount = gridModel.rowCount

        var tblPrAttrs: [(String, String)] = []
        if table.hasHeaderRow { tblPrAttrs.append(("firstRow", "1")) }
        if table.hasBandedRows { tblPrAttrs.append(("bandRow", "1")) }
        if table.hasBandedColumns { tblPrAttrs.append(("bandCol", "1")) }

        var tblPrChildren: [SwiftOfficeCore.XMLElement] = []
        if let styleGUID = table.styleGUID, !styleGUID.isEmpty {
            tblPrChildren.append(SwiftOfficeCore.XMLElement("a:tableStyleId", text: styleGUID))
        }
        let tblPr = SwiftOfficeCore.XMLElement("a:tblPr", tblPrAttrs, elements: tblPrChildren)
        let tblGrid = SwiftOfficeCore.XMLElement(
            "a:tblGrid", [],
            elements: resolvedWidths.map { SwiftOfficeCore.XMLElement("a:gridCol", [("w", String(max(0, $0.emu)))]) }
        )

        var trElements: [SwiftOfficeCore.XMLElement] = []
        for r in 0..<rowCount {
            let rowHeight = max(0, table.rows[r].height.emu)
            let isHeaderRow = table.hasHeaderRow && r == 0
            let tcElements = (0..<colCount).map { c -> SwiftOfficeCore.XMLElement in
                let slot: ResolvedTableGrid.Slot = c < gridModel.colCount ? gridModel.slots[r][c] : .empty
                return serializeTableSlot(slot, rowIndex: r, isHeaderRow: isHeaderRow, table: table, slidePartPath: slidePartPath)
            }
            trElements.append(SwiftOfficeCore.XMLElement("a:tr", [("h", String(rowHeight))], elements: tcElements))
        }

        let totalWidthEmu = tableElement.frame.width.emu > 0
            ? tableElement.frame.width.emu
            : resolvedWidths.reduce(Int64(0)) { $0 + max(0, $1.emu) }
        let totalHeightEmu = tableElement.frame.height.emu > 0 ? tableElement.frame.height.emu : table.totalHeight.emu

        let xfrm = SwiftOfficeCore.XMLElement("p:xfrm", [], elements: [
            SwiftOfficeCore.XMLElement("a:off", [("x", String(tableElement.frame.x.emu)), ("y", String(tableElement.frame.y.emu))]),
            SwiftOfficeCore.XMLElement("a:ext", [("cx", String(max(0, totalWidthEmu))), ("cy", String(max(0, totalHeightEmu)))])
        ])
        let tbl = SwiftOfficeCore.XMLElement("a:tbl", [], elements: [tblPr, tblGrid] + trElements)

        return SwiftOfficeCore.XMLElement("p:graphicFrame", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvGraphicFramePr", [], elements: [
                cNvPr,
                SwiftOfficeCore.XMLElement("p:cNvGraphicFramePr", [], elements: [
                    SwiftOfficeCore.XMLElement("a:graphicFrameLocks", [("noGrp", "1")])
                ]),
                SwiftOfficeCore.XMLElement("p:nvPr")
            ]),
            xfrm,
            SwiftOfficeCore.XMLElement("a:graphic", [], elements: [
                SwiftOfficeCore.XMLElement(
                    "a:graphicData",
                    [("uri", "http://schemas.openxmlformats.org/drawingml/2006/table")],
                    elements: [tbl]
                )
            ])
        ])
    }

    private static func resolveTableColumnWidths(
        tableElement: SlideTableElement,
        inferredCols: Int
    ) -> [Length] {
        let table = tableElement.table
        if table.columnWidths.count >= inferredCols {
            return Array(table.columnWidths.prefix(inferredCols))
        }
        if table.columnWidths.isEmpty {
            let fallbackTotal = tableElement.frame.width.emu > 0 ? tableElement.frame.width : .inches(10)
            return SlideTable.distributeWidth(fallbackTotal, across: inferredCols)
        }
        var padded = table.columnWidths
        let extraWidth = padded.last ?? .inches(1.5)
        while padded.count < inferredCols { padded.append(extraWidth) }
        return padded
    }

    private mutating func serializeTableSlot(
        _ slot: ResolvedTableGrid.Slot,
        rowIndex: Int,
        isHeaderRow: Bool,
        table: SlideTable,
        slidePartPath: String
    ) -> SwiftOfficeCore.XMLElement {
        switch slot {
        case .origin(let cell, let cSpan, let rSpan):
            var tcAttrs: [(String, String)] = []
            if rSpan > 1 { tcAttrs.append(("rowSpan", String(rSpan))) }
            if cSpan > 1 { tcAttrs.append(("gridSpan", String(cSpan))) }

            var adjustedBody = cell.text
            if isHeaderRow, let hdrTextColor = table.headerTextColor {
                for pIdx in adjustedBody.paragraphs.indices {
                    for rIdx in adjustedBody.paragraphs[pIdx].runs.indices
                    where adjustedBody.paragraphs[pIdx].runs[rIdx].style.color == nil {
                        adjustedBody.paragraphs[pIdx].runs[rIdx].style.color = hdrTextColor
                    }
                }
            }
            let txBody = serializeTextBody(adjustedBody, tagName: "a:txBody", partPath: slidePartPath)
            let tcPr = buildTableCellProperties(cell: cell, rowIndex: rowIndex, table: table)
            return SwiftOfficeCore.XMLElement("a:tc", tcAttrs, elements: [txBody, tcPr])

        case .continuation(let hMerge, let vMerge, let originCell):
            var tcAttrs: [(String, String)] = []
            if hMerge { tcAttrs.append(("hMerge", "1")) }
            if vMerge { tcAttrs.append(("vMerge", "1")) }
            let emptyTxBody = SwiftOfficeCore.XMLElement("a:txBody", [], elements: [
                SwiftOfficeCore.XMLElement("a:bodyPr"),
                SwiftOfficeCore.XMLElement("a:lstStyle"),
                SwiftOfficeCore.XMLElement("a:p", [], elements: [
                    SwiftOfficeCore.XMLElement("a:endParaRPr", [("lang", defaultLanguage)])
                ])
            ])
            let tcPr = buildTableCellProperties(cell: originCell, rowIndex: rowIndex, table: table)
            return SwiftOfficeCore.XMLElement("a:tc", tcAttrs, elements: [emptyTxBody, tcPr])

        case .empty:
            let emptyCell = SlideTableCell("")
            let txBody = serializeTextBody(emptyCell.text, tagName: "a:txBody", partPath: slidePartPath)
            let tcPr = buildTableCellProperties(cell: emptyCell, rowIndex: rowIndex, table: table)
            return SwiftOfficeCore.XMLElement("a:tc", [], elements: [txBody, tcPr])
        }
    }

    private func buildTableCellProperties(
        cell: SlideTableCell,
        rowIndex: Int,
        table: SlideTable
    ) -> SwiftOfficeCore.XMLElement {
        let attrs: [(String, String)] = [
            ("marL", String(cell.insets.leading.emu)),
            ("marR", String(cell.insets.trailing.emu)),
            ("marT", String(cell.insets.top.emu)),
            ("marB", String(cell.insets.bottom.emu)),
            ("anchor", cell.verticalAnchor.rawValue)
        ]

        var children: [SwiftOfficeCore.XMLElement] = []
        if let left = cell.borders.leading ?? table.gridBorder { children.append(DrawingMLXML.line(left, tagName: "a:lnL")) }
        if let right = cell.borders.trailing ?? table.gridBorder { children.append(DrawingMLXML.line(right, tagName: "a:lnR")) }
        if let top = cell.borders.top ?? table.gridBorder { children.append(DrawingMLXML.line(top, tagName: "a:lnT")) }
        if let bottom = cell.borders.bottom ?? table.gridBorder { children.append(DrawingMLXML.line(bottom, tagName: "a:lnB")) }

        if let explicitFill = cell.fill {
            children.append(DrawingMLXML.fill(explicitFill))
        } else if table.hasHeaderRow && rowIndex == 0, let headerFill = table.headerFill {
            children.append(SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(headerFill)]))
        } else if table.hasBandedRows, let bandedFill = table.bandedRowFill,
                  (table.hasHeaderRow ? rowIndex : rowIndex + 1) % 2 == 1 {
            children.append(SwiftOfficeCore.XMLElement("a:solidFill", [], elements: [DrawingMLXML.color(bandedFill)]))
        }
        return SwiftOfficeCore.XMLElement("a:tcPr", attrs, elements: children)
    }

    private mutating func serializeChart(
        _ chartElement: ChartElement,
        id: Int,
        slidePartPath: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let chartPartPath = try writeChartPart(chartElement)
        let slideChartRelId = addContentRelationship(
            from: slidePartPath, type: OPCRelationshipTypes.chart,
            target: OPCPackage.relativeTarget(to: chartPartPath, from: slidePartPath)
        )
        let cNvPr = buildNonVisualDrawingProps(
            id: id, name: chartElement.name ?? "Chart \(id)", altText: chartElement.altText,
            isDecorative: false, hyperlink: nil, partPath: slidePartPath
        )

        let widthEmu = chartElement.frame.width.emu > 0 ? chartElement.frame.width.emu : Length.inches(6).emu
        let heightEmu = chartElement.frame.height.emu > 0 ? chartElement.frame.height.emu : Length.inches(4).emu

        return SwiftOfficeCore.XMLElement("p:graphicFrame", [], elements: [
            SwiftOfficeCore.XMLElement("p:nvGraphicFramePr", [], elements: [
                cNvPr, SwiftOfficeCore.XMLElement("p:cNvGraphicFramePr"), SwiftOfficeCore.XMLElement("p:nvPr")
            ]),
            SwiftOfficeCore.XMLElement("p:xfrm", [], elements: [
                SwiftOfficeCore.XMLElement("a:off", [("x", String(chartElement.frame.x.emu)), ("y", String(chartElement.frame.y.emu))]),
                SwiftOfficeCore.XMLElement("a:ext", [("cx", String(max(0, widthEmu))), ("cy", String(max(0, heightEmu)))])
            ]),
            SwiftOfficeCore.XMLElement("a:graphic", [], elements: [
                SwiftOfficeCore.XMLElement("a:graphicData", [("uri", OPCNamespaces.chartML)], elements: [
                    SwiftOfficeCore.XMLElement(
                        "c:chart",
                        [("xmlns:c", OPCNamespaces.chartML), ("xmlns:r", OPCNamespaces.relationships), ("r:id", slideChartRelId)]
                    )
                ])
            ])
        ])
    }

    private mutating func serializePreservedElement(
        _ preserved: PreservedElement,
        idAllocator: inout SlideShapeIDAllocator,
        slidePartPath: String,
        sourceSlidePartPath: String?
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        var relMap: [String: String] = [:]
        let baseSlide = OPCPackage.normalizePartPath(sourceSlidePartPath ?? slidePartPath)

        for rel in preserved.relationships {
            let finalTarget: String
            if rel.type.hasSuffix("/theme") {
                guard !rel.isExternal else { continue }
                let path = try checkedThemePath(OPCPackage.resolveTarget(rel.target, relativeTo: baseSlide))
                finalTarget = OPCPackage.relativeTarget(to: path, from: slidePartPath)
            } else if rel.isExternal {
                let trimmed = rel.target.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      let safeURL = LinkSafety.exportAddress(trimmed) else {
                    continue
                }
                finalTarget = safeURL
            } else {
                let isRootAnchored = rel.target.hasPrefix("/")
                    || rel.target.hasPrefix("ppt/")
                    || rel.target.hasPrefix("customXml/")
                let rawAbsTarget = isRootAnchored
                    ? OPCPackage.normalizePartPath(rel.target)
                    : OPCPackage.resolveTarget(rel.target, relativeTo: baseSlide)
                let selfSlide = OPCPackage.normalizePartPath(slidePartPath)
                let absTarget = resolveOutputPartPath(rawAbsTarget, fallbackSlidePath: selfSlide) ?? selfSlide
                guard plannedSlidePaths.contains(absTarget) || package.hasPart(absTarget) else { continue }
                finalTarget = OPCPackage.relativeTarget(to: absTarget, from: slidePartPath)
            }
            let newId = addContentRelationship(
                from: slidePartPath, type: rel.type, target: finalTarget, isExternal: rel.isExternal
            )
            relMap[rel.oldId] = newId
        }

        let activeRelIDs = Set(package.relationships(for: slidePartPath).map(\.id))
        var element = Self.remapAndSanitizePreservedXML(
            in: preserved.xml, using: relMap, activeRelIDs: activeRelIDs
        )
        Self.reassignShapeIDs(
            in: &element,
            idAllocator: &idAllocator,
            preferredTopID: preserved.shapeID,
            overrideTopName: preserved.name
        )
        if let frame = preserved.frame {
            Self.applyTopLevelFrame(frame, to: &element)
        }
        return element
    }

    static func remapAndSanitizePreservedXML(
        in element: SwiftOfficeCore.XMLElement,
        using map: [String: String],
        activeRelIDs: Set<String>
    ) -> SwiftOfficeCore.XMLElement {
        var updated = element
        var keptAttrs: [SwiftOfficeCore.XMLAttribute] = []
        keptAttrs.reserveCapacity(updated.attributes.count)
        for var attr in updated.attributes {
            if element.isRelationshipAttribute(attr) && !attr.value.isEmpty {
                if let replacement = map[attr.value] {
                    attr.value = replacement
                    keptAttrs.append(attr)
                } else if activeRelIDs.contains(attr.value) {
                    keptAttrs.append(attr)
                }
            } else {
                keptAttrs.append(attr)
            }
        }
        updated.attributes = keptAttrs
        updated.children = updated.children.compactMap { child in
            switch child {
            case .text(let s):
                return .text(s)
            case .element(let childEl):
                let sanitized = remapAndSanitizePreservedXML(
                    in: childEl, using: map, activeRelIDs: activeRelIDs
                )
                if (sanitized.localName == "hlinkClick" || sanitized.localName == "hlinkHover")
                    && PackageReader.relIdAttribute(on: sanitized) == nil {
                    let action = sanitized.attribute(localName: "action") ?? ""
                    if action.isEmpty || action.lowercased() == "ppaction://hlinksldjump" { return nil }
                }
                return .element(sanitized)
            }
        }
        return updated
    }
}

extension TextBody {
    /// The text of `Slide.title` and `Slide.subtitle`: a title is one paragraph, and every other line is one of its own.
    static func placeholder(_ text: String, isTitle: Bool = false, suppressesBullets: Bool = false) -> TextBody {
        let bullet: BulletStyle = suppressesBullets ? .none : .inherited
        var body = isTitle ? TextBody(paragraphs: [TextParagraph(text)]) : TextBody(text)
        for index in body.paragraphs.indices { body.paragraphs[index].style.bullet = bullet }
        body.inheritsAutofit = true
        return body
    }
}
