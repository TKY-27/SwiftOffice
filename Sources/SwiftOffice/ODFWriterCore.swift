import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument

// MARK: - Shared ODF Writer Style Registry and Package Builder

struct ODFMediaEntry: Sendable {
    var path: String
    var mediaType: String
    var data: Data
}

struct ODFArchivePart: Sendable {
    var path: String
    var data: Data
    var compress: Bool
}

struct ODFPageDimensions: Sendable {
    var widthPt: Double
    var heightPt: Double
    var margins: WordMargins?
}

struct ODFWriterRegistry {
    var password: String?
    var report: ConversionIssues?
    var pageLayouts: [SwiftOfficeCore.XMLElement] = []
    var nextParagraphMaster: String?
    var masterPages: [SwiftOfficeCore.XMLElement] = []
    var changes: [SwiftOfficeCore.XMLElement] = []
    var openComments: Set<Int> = []
    var depth = 0
    var inMaster = false
    var theme: Theme = .office
    var listNumbers = WordListNumbers()
    var wordStyles: WordParagraphStyles?
    var paragraphNames: [String: String] = [:]
    var namedParagraphStyles: [SwiftOfficeCore.XMLElement] = []
    var paragraphKeys: [SwiftOfficeCore.XMLElement: String] = [:]
    var tooDeep = false
    var tooLarge = false
    var autoStyles: [SwiftOfficeCore.XMLElement] = []
    var sharedStyles: [SwiftOfficeCore.XMLElement] = []
    var mappedStyles: [SwiftOfficeCore.XMLElement: String] = [:]
    var cellStyles: [CellStyle: String] = [:]
    var conditionalStyles: [CellStyle: String] = [:]
    var textStyles: [SwiftOfficeCore.XMLElement: String] = [:]
    var styleKeys: [String: String] = [:]
    var timeFormats: [String: Bool] = [:]
    var fontNames: Set<String> = ["Liberation Sans", "Liberation Serif"]
    var charts: [SwiftOfficeCore.XMLDocument] = []
    var mediaEntries: [ODFMediaEntry] = []

    mutating func registerImage(_ data: Data) -> String {
        let info = ODFArchiveHelper.detectImageMediaInfo(data)
        let idx = mediaEntries.count + 1
        let path = "Pictures/image\(idx).\(info.ext)"
        mediaEntries.append(ODFMediaEntry(path: path, mediaType: info.mime, data: data))
        return path
    }

    mutating func internTextStyle(_ run: WordRunFormat, baseline: Double? = nil) -> String? {
        var properties = textProperties(run)
        if let baseline, baseline.isFinite { properties["style:text-position"] = "\(baseline)% 100%" }
        guard !properties.isEmpty else { return nil }
        let node = XMLElement(odfName: "style:text-properties", properties)
        if let name = textStyles[node] { return name }
        let name = "T\(textStyles.count + 1)"
        textStyles[node] = name
        autoStyles.append(XMLElement(odfName: "style:style", ["style:name": name, "style:family": "text"], elements: [node]))
        return name
    }

    mutating func internCellStyle(_ style: CellStyle) -> String? {
        let fgHex = style.fontColor?.hexString
        let bgHex = style.backgroundColor?.hexString
        if let fName = style.fontName, !fName.isEmpty { fontNames.insert(fName) }
        if style == CellStyle() { return nil }
        if let existing = cellStyles[style] { return existing }
        var dataStyleName: String?
        if let fmt = style.numberFormat, !fmt.isEmpty { dataStyleName = internDataFormat(fmt) }

        let name = "ce\(cellStyles.count + 1)"
        cellStyles[style] = name
        var attrs: [String: String] = ["style:name": name, "style:family": "table-cell"]
        if let dsName = dataStyleName { attrs["style:data-style-name"] = dsName }

        var children = cellProperties(style, background: bgHex)
        var tProps: [String: String] = [:]
        if style.isUnderlined { tProps["style:text-underline-style"] = "solid" }
        if style.isStrikethrough { tProps["style:text-line-through-style"] = "solid" }
        if style.isBold { tProps["fo:font-weight"] = "bold" }
        if style.isItalic { tProps["fo:font-style"] = "italic" }
        for script in ["asian", "complex"] {
            tProps["style:font-weight-" + script] = tProps["fo:font-weight"]
            tProps["style:font-style-" + script] = tProps["fo:font-style"]
        }
        if let sizePt = style.fontSize, sizePt > 0 { tProps["fo:font-size"] = ODFXML.formatPoints(sizePt) }
        if let fName = style.fontName, !fName.isEmpty {
            tProps["style:font-name"] = fName
            tProps["fo:font-family"] = fName
        }
        if let fgVal = fgHex { tProps["fo:color"] = "#\(fgVal)" }
        if !tProps.isEmpty { children.append(XMLElement(odfName: "style:text-properties", tProps, elements: [])) }

        autoStyles.append(XMLElement(odfName: "style:style", attrs, elements: children))
        return name
    }

    mutating func showsOnlyTime(_ format: String) -> Bool {
        if let known = timeFormats[format] { return known }
        let result = ODFNumberFormats.showsOnlyTime(format)
        timeFormats[format] = result
        return result
    }

    private mutating func internDataFormat(_ formatCode: String) -> String {
        let key = "NF|\(formatCode)"
        if let existing = styleKeys[key] { return existing }
        let name = "N\(styleKeys.count + 1)"
        styleKeys[key] = name
        if let styles = ODFNumberFormats.dataStyles(for: formatCode, name: name) {
            autoStyles += styles
            return name
        }
        let lower = formatCode.lowercased()
        let dec = lower.contains(".00") ? "2" : (lower.contains(".0") ? "1" : "0")

        if lower.contains("%") {
            autoStyles.append(XMLElement(odfName: "number:percentage-style", ["style:name": name], elements: [
                XMLElement(
                    odfName: "number:number",
                    ["number:decimal-places": dec, "number:min-integer-digits": "1"],
                    elements: []
                ),
                XMLElement.odfText("number:text", [:], "%")
            ]))
        } else if lower.contains("y") && (lower.contains("m") || lower.contains("d")) {
            autoStyles.append(XMLElement(odfName: "number:date-style", ["style:name": name], elements: [
                XMLElement(odfName: "number:year", ["number:style": "long"], elements: []),
                XMLElement.odfText("number:text", [:], "-"),
                XMLElement(odfName: "number:month", ["number:style": "long"], elements: []),
                XMLElement.odfText("number:text", [:], "-"),
                XMLElement(odfName: "number:day", ["number:style": "long"], elements: [])
            ]))
        } else {
            let grp = lower.contains(",") ? "true" : "false"
            autoStyles.append(XMLElement(odfName: "number:number-style", ["style:name": name], elements: [
                XMLElement(
                    odfName: "number:number",
                    ["number:decimal-places": dec, "number:min-integer-digits": "1", "number:grouping": grp],
                    elements: []
                )
            ]))
        }
        return name
    }

    mutating func internColumnStyle(widthPt: Double) -> String {
        let formatted = ODFXML.formatPoints(widthPt)
        let key = "CO|\(formatted)"
        if let existing = styleKeys[key] { return existing }
        let name = "co\(styleKeys.count + 1)"
        styleKeys[key] = name
        autoStyles.append(XMLElement(
            odfName: "style:style",
            ["style:name": name, "style:family": "table-column"],
            elements: [XMLElement(
                odfName: "style:table-column-properties",
                ["style:column-width": formatted],
                elements: []
            )]
        ))
        return name
    }

    mutating func internTableStyle(display: Bool, alignment: WordAlignment? = nil) -> String {
        let key = "TA|\(display)|\(alignment?.rawValue ?? "")"
        var props = ["table:display": String(display)]
        props["table:align"] = alignment == .justified ? "margins" : alignment?.rawValue
        if let existing = styleKeys[key] { return existing }
        let name = "ta\(styleKeys.count + 1)"
        styleKeys[key] = name
        autoStyles.append(XMLElement(
            odfName: "style:style",
            ["style:name": name, "style:family": "table"],
            elements: [XMLElement(
                odfName: "style:table-properties",
                props,
                elements: []
            )]
        ))
        return name
    }

    mutating func internRowStyle(heightPt: Double, exact: Bool = true) -> String {
        let formatted = ODFXML.formatPoints(heightPt)
        let key = "RO|\(formatted)|\(exact)"
        if let existing = styleKeys[key] { return existing }
        let name = "ro\(styleKeys.count + 1)"
        styleKeys[key] = name
        autoStyles.append(XMLElement(
            odfName: "style:style",
            ["style:name": name, "style:family": "table-row"],
            elements: [XMLElement(
                odfName: "style:table-row-properties",
                exact ? ["style:row-height": formatted, "style:use-optimal-row-height": "false"] : ["style:min-row-height": formatted],
                elements: []
            )]
        ))
        return name
    }

    func makeFontFaceDecls() -> SwiftOfficeCore.XMLElement {
        let faces = fontNames.sorted().map {
            XMLElement(odfName: "style:font-face", ["style:name": $0, "svg:font-family": $0], elements: [])
        }
        return XMLElement(odfName: "office:font-face-decls", [:], elements: faces)
    }

    func finalizePackage(
        format: OpenDocumentCodec.ODFFormat,
        properties: DocumentProperties,
        pageDims: ODFPageDimensions,
        bodyChild: SwiftOfficeCore.XMLElement
    ) throws(OfficeError) -> Data {
        if tooLarge { throw .outputTooLarge }
        if tooDeep { throw .unsupportedConversion("OpenDocument content is nested too deeply") }
        let contentDoc = XMLDocument(root: XMLElement(
            odfName: "office:document-content",
            ODFNamespaces.contentRootAttributes(),
            elements: [
                makeFontFaceDecls(),
                XMLElement(odfName: "office:automatic-styles", [:], elements: autoStyles),
                XMLElement(odfName: "office:body", [:], elements: [bodyChild])
            ]
        ))
        var parts: [ODFArchivePart] = [
            ODFArchivePart(
                path: "meta.xml",
                data: try XMLWriter.serialize(buildMeta(properties)),
                compress: true
            ),
            ODFArchivePart(
                path: "styles.xml",
                data: try XMLWriter.serialize(buildStyles(format: format, pageDims: pageDims)),
                compress: true
            ),
            ODFArchivePart(
                path: "content.xml",
                data: try XMLWriter.serialize(contentDoc),
                compress: true
            )
        ]
        for (index, chart) in charts.enumerated() {
            parts.append(ODFArchivePart(path: "Object \(index + 1)/content.xml", data: try XMLWriter.serialize(chart), compress: true))
        }
        for media in mediaEntries {
            parts.append(ODFArchivePart(path: media.path, data: media.data, compress: false))
        }
        var manifest = buildManifest(format: format)
        if let password { try ODFEncryption.encrypt(&parts, manifest: &manifest, password: password) }
        parts.insert(ODFArchivePart(path: "META-INF/manifest.xml", data: try XMLWriter.serialize(manifest), compress: true), at: 0)
        return try ODFZIPPacker.pack(mimeType: format.mimeType, parts: parts)
    }

    private func buildMeta(_ props: DocumentProperties) -> XMLDocument {
        var nodes: [XMLElement] = [XMLElement.odfText("meta:generator", [:], "SwiftOffice/1.0")]
        if let title = props.title, !title.isEmpty { nodes.append(XMLElement.odfText("dc:title", [:], title)) }
        if let subject = props.subject, !subject.isEmpty { nodes.append(XMLElement.odfText("dc:subject", [:], subject)) }
        if let desc = props.description, !desc.isEmpty { nodes.append(XMLElement.odfText("dc:description", [:], desc)) }
        if let author = props.author, !author.isEmpty {
            nodes.append(XMLElement.odfText("meta:initial-creator", [:], author))
        }
        if let editor = props.lastModifiedBy ?? props.author, !editor.isEmpty {
            nodes.append(XMLElement.odfText("dc:creator", [:], editor))
        }
        for rawToken in props.keywords {
            let clean = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { nodes.append(XMLElement.odfText("meta:keyword", [:], clean)) }
        }
        return XMLDocument(root: XMLElement(
            odfName: "office:document-meta",
            ODFNamespaces.metaRootAttributes(),
            elements: [XMLElement(odfName: "office:meta", [:], elements: nodes)]
        ))
    }

    private static func standardStyles() -> [XMLElement] {
        let titleAttrs = ["style:name": "Title", "style:family": "paragraph", "style:parent-style-name": "Standard"]
        var named: [XMLElement] = [
            XMLElement(odfName: "style:style", ["style:name": "Standard", "style:family": "paragraph"], elements: []),
            XMLElement(odfName: "style:style", titleAttrs, elements: [
                XMLElement(odfName: "style:text-properties", ["fo:font-size": "24pt", "fo:font-weight": "bold"], elements: [])
            ])
        ]
        let sizes = [20, 16, 14, 12, 11, 10]
        for lvl in 1 ... 6 {
            let textProps = ["fo:font-size": "\(sizes[lvl - 1])pt", "fo:font-weight": "bold"]
            named.append(XMLElement(
                odfName: "style:style",
                [
                    "style:name": "Heading_20_\(lvl)", "style:display-name": "Heading \(lvl)",
                    "style:family": "paragraph", "style:parent-style-name": "Standard",
                    "style:default-outline-level": "\(lvl)"
                ],
                elements: [XMLElement(odfName: "style:text-properties", textProps, elements: [])]
            ))
        }
        return named
    }

    private func buildStyles(format: OpenDocumentCodec.ODFFormat, pageDims: ODFPageDimensions) -> XMLDocument {
        let named = format == .odt ? namedParagraphStyles : Self.standardStyles()
        let layouts = pageLayouts.isEmpty ? [pageLayout(pageDims, name: "PM1", margin: format == .odp ? 0 : 54)] : pageLayouts
        let storyStyles = masterPages.contains { !$0.children.isEmpty } ? autoStyles : []
        let masterAttrs = ["style:name": "Standard", "style:page-layout-name": "PM1"]
        return XMLDocument(root: XMLElement(
            odfName: "office:document-styles",
            ODFNamespaces.stylesRootAttributes(),
            elements: [
                makeFontFaceDecls(),
                XMLElement(odfName: "office:styles", [:], elements: named + sharedStyles),
                XMLElement(odfName: "office:automatic-styles", [:], elements: layouts + storyStyles),
                XMLElement(odfName: "office:master-styles", [:], elements: masterPages.isEmpty ? [
                    XMLElement(odfName: "style:master-page", masterAttrs, elements: [])
                ] : masterPages)
            ]
        ))
    }

    private func buildManifest(format: OpenDocumentCodec.ODFFormat) -> XMLDocument {
        let rootAttrs = [
            "manifest:full-path": "/",
            "manifest:version": "1.3",
            "manifest:media-type": format.mimeType
        ]
        var entries: [XMLElement] = [
            XMLElement(odfName: "manifest:file-entry", rootAttrs, elements: []),
            XMLElement(
                odfName: "manifest:file-entry",
                ["manifest:full-path": "meta.xml", "manifest:media-type": "text/xml"],
                elements: []
            ),
            XMLElement(
                odfName: "manifest:file-entry",
                ["manifest:full-path": "styles.xml", "manifest:media-type": "text/xml"],
                elements: []
            ),
            XMLElement(
                odfName: "manifest:file-entry",
                ["manifest:full-path": "content.xml", "manifest:media-type": "text/xml"],
                elements: []
            )
        ]
        for index in charts.indices {
            let path = "Object \(index + 1)/"
            entries.append(XMLElement(odfName: "manifest:file-entry", [
                "manifest:full-path": path, "manifest:media-type": "application/vnd.oasis.opendocument.chart"
            ]))
            entries.append(XMLElement(odfName: "manifest:file-entry", [
                "manifest:full-path": path + "content.xml", "manifest:media-type": "text/xml"
            ]))
        }
        for media in mediaEntries {
            entries.append(XMLElement(
                odfName: "manifest:file-entry",
                ["manifest:full-path": media.path, "manifest:media-type": media.mediaType],
                elements: []
            ))
        }
        return XMLDocument(root: XMLElement(
            odfName: "manifest:manifest",
            ["xmlns:manifest": ODFNamespaces.manifest, "manifest:version": "1.3"],
            elements: entries
        ))
    }
}

// MARK: - ZIP Packer (ODF 1.2 Part 3 §3.3)

enum ODFZIPPacker {
    static func pack(mimeType: String, parts: [ODFArchivePart]) throws(OfficeError) -> Data {
        let mimePayload = Data(mimeType.utf8)
        var fullParts = [ODFArchivePart(path: "mimetype", data: mimePayload, compress: false)]
        fullParts.append(contentsOf: parts)

        let candidate = try ZIPArchive(
            entries: fullParts.map { ZIPEntry(path: $0.path, data: $0.data, compress: $0.compress) }
        ).serialize()
        guard satisfiesODFMimetypeHeader(candidate, mimeLength: mimePayload.count) else {
            throw .damaged("The OpenDocument ZIP must start with an uncompressed mimetype entry without extra fields")
        }
        return candidate
    }

    private static func satisfiesODFMimetypeHeader(_ zip: Data, mimeLength: Int) -> Bool {
        guard zip.count >= 38 + mimeLength else { return false }
        let base = zip.startIndex
        guard readU32(zip, at: base) == 0x0403_4B50,
              (readU16(zip, at: base + 6) & 0x0008) == 0,
              readU16(zip, at: base + 8) == 0,
              readU32(zip, at: base + 18) == mimeLength,
              readU32(zip, at: base + 22) == mimeLength,
              Int(readU16(zip, at: base + 26)) == 8,
              Int(readU16(zip, at: base + 28)) == 0 else {
            return false
        }
        return zip[(base + 30) ..< (base + 38)].elementsEqual("mimetype".utf8)
    }

    private static func readU16(_ data: Data, at pos: Int) -> UInt16 {
        UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8)
    }

    private static func readU32(_ data: Data, at pos: Int) -> UInt32 {
        let low = UInt32(data[pos]) | (UInt32(data[pos + 1]) << 8)
        let high = (UInt32(data[pos + 2]) << 16) | (UInt32(data[pos + 3]) << 24)
        return low | high
    }
}
