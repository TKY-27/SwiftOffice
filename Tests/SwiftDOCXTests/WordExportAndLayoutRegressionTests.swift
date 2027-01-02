import Foundation
import Testing
@testable import SwiftDOCX
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender

@Suite("Word export, validation, math and layout regressions")
struct WordExportAndLayoutRegressionTests {
    @Test func markdownAndHTMLEscapingURLSafetyShapeNestingNotesAndTableSpans() throws {
        var props = DocumentProperties()
        props.title = "TitleLine1\nTitleLine2"
        let asset = ImageAsset(
            data: WordFixtures.png,
            formatHint: .png,
            suggestedFileName: "my photo (1).png"
        )
        let doc = WordDocument(
            blocks: [
                .paragraph(WordParagraph(content: [
                    .text(WordRun("LinkNL", hyperlink: "https://example.com/a b(1)\nnext")),
                    .text(WordRun("DataLink", hyperlink: "data:text/html,<script>alert(1)</script>")),
                    .image(WordImage(image: asset, width: 20, height: 20, altText: "Alt1\nAlt2")),
                    .shape(WordShape(width: 80, height: 40, textBlocks: [.paragraph("BoxPara")])),
                    .footnoteReference(5),
                    .endnoteReference(2)
                ])),
                .table(WordTable(rows: [
                    WordTableRow(cells: [
                        WordTableCell(blocks: [
                            .table(WordTable([["Nested|Pipe", "<script>alert(1)</script>&x"]]))
                        ])
                    ])
                ])),
                .table(WordTable(rows: [
                    WordTableRow(cells: [
                        WordTableCell(blocks: [.paragraph("Span2")], columnSpan: 2, verticalMerge: .restart)
                    ]),
                    WordTableRow(cells: [
                        WordTableCell(blocks: [], columnSpan: 1, verticalMerge: .continue),
                        WordTableCell(blocks: [.paragraph("Col2Only")], columnSpan: 1, verticalMerge: nil)
                    ])
                ]))
            ],
            footnotes: [
                WordNote(id: 5, blocks: [.paragraph(WordParagraph(content: [
                    .text(WordRun("Fn <script>x</script> | a&b", hyperlink: "javascript:alert(1)"))
                ]))])
            ],
            endnotes: [
                WordNote(id: 2, text: "En <img src=x onerror=alert(1)>")
            ],
            properties: props
        )

        let md = doc.markdown()
        #expect(md.contains("[LinkNL](https://example.com/a%20b%281%29%0Anext)"))
        #expect(!md.contains("data:text/html"))
        #expect(!md.contains("javascript:"))
        #expect(md.contains("![Alt1 Alt2](my%20photo%20%281%29.png)"))
        #expect(md.contains("Nested\\|Pipe"))
        #expect(md.contains("\\<script\\>alert(1)\\</script\\>\\&x"))
        #expect(md.contains("[^5]: Fn \\<script\\>x\\</script\\> \\| a\\&b"))
        #expect(md.contains("[^en2]: En \\<img src=x onerror=alert(1)\\>"))

        let html = try doc.html()
        #expect(html.contains("<title>TitleLine1 TitleLine2</title>"))
        #expect(html.contains("href=\"https://example.com/a%20b(1)%0Anext\""))
        #expect(html.contains("alt=\"Alt1&#10;Alt2\""))
        #expect(!html.contains("<span class=\"shape\"><p>"))
        #expect(html.contains("<span class=\"shape\">BoxPara</span>"))
        #expect(html.contains("<section class=\"footnotes\">\n<ol>\n<li id=\"fn-5\" value=\"1\">"))
        #expect(html.contains("<section class=\"endnotes\">\n<ol>\n<li id=\"en-2\" value=\"1\" style=\"list-style-type: lower-roman\">"))
        #expect(!html.contains("colspan=\"2\" rowspan=\"2\""))
        #expect(html.contains("<tr><td></td><td><p>Col2Only</p>\n</td></tr>"))
    }

    @Test func validatorCoversNotesCommentsBookmarksAcrossPartsAndRaggedMerges() {
        var hdrPara = WordParagraph("Header Anchor")
        hdrPara.bookmarks = ["hdr_anchor"]
        var dupPara = WordParagraph("Note Anchor")
        dupPara.bookmarks = ["shared_bm"]
        var bodyPara = WordParagraph(content: [
            .text(WordRun("ToHeader", hyperlink: "#hdr_anchor")),
            .text(WordRun("ToMissing", hyperlink: "#missing_anchor")),
            .footnoteReference(1),
            .endnoteReference(1),
            .commentReference(1)
        ])
        bodyPara.bookmarks = ["shared_bm"]

        let doc = WordDocument(
            blocks: [
                .paragraph(bodyPara),
                .table(WordTable(rows: [
                    WordTableRow(cells: [
                        WordTableCell(blocks: [.paragraph("R")], columnSpan: 2, verticalMerge: .restart)
                    ]),
                    WordTableRow(cells: [
                        WordTableCell(blocks: [], columnSpan: 1, verticalMerge: .continue),
                        WordTableCell(blocks: [.paragraph("U")], columnSpan: 1, verticalMerge: nil)
                    ])
                ]))
            ],
            header: [.paragraph(hdrPara)],
            footnotes: [
                WordNote(id: 1, blocks: [
                    .paragraph(dupPara),
                    .paragraph(WordParagraph(content: [
                        .text(WordRun("UNC", hyperlink: "\\\\evil.host\\share\\f")),
                        .text(WordRun("Bad\u{0001}"))
                    ]))
                ])
            ],
            endnotes: [
                WordNote(id: 1, blocks: [.paragraph(WordParagraph(content: [
                    .text(WordRun("JS", hyperlink: "javascript:alert(1)")),
                    .footnoteReference(99)
                ]))])
            ],
            comments: [
                WordComment(id: 1, author: "M", blocks: [.paragraph(WordParagraph(content: [
                    .text(WordRun("File", hyperlink: "file:///etc/passwd"))
                ]))])
            ]
        )

        let issues = doc.validate().issues
        let codes = Set(issues.map(\.code))
        #expect(issues.contains { $0.code == "DOCX_DUPLICATE_BOOKMARK" && $0.severity == .warning })
        #expect(issues.contains { $0.code == "DOCX_INVALID_XML_CHAR" && $0.severity == .error })
        #expect(issues.filter { $0.code == "DOCX_UNSAFE_HYPERLINK" }.allSatisfy { $0.severity == .warning })
        #expect(codes.contains("DOCX_ORPHAN_VERTICAL_MERGE"))
        #expect(codes.contains("DOCX_INVALID_XML_CHAR"))
        #expect(codes.contains("DOCX_UNRESOLVED_FOOTNOTE"))
        #expect(codes.filter { $0 == "DOCX_UNRESOLVED_BOOKMARK" }.count == 1)
        #expect(issues.filter { $0.code == "DOCX_UNSAFE_HYPERLINK" }.count == 3)
        #expect(!issues.contains { $0.message.contains("#hdr_anchor") })
    }

    @Test func numberingXSDOrderLibreOfficeZeroDatesAndNoteIDZeroOneInterop() throws {
        var pkg = try OPCPackage(data: WordDocument(blocks: [.listItem("Seed", kind: .bullet)]).data())
        let macNumXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:numbering xmlns:w="\(WordNamespaces.w)">
          <w:abstractNum w:abstractNumId="0">
            <w:multiLevelType w:val="hybridMultilevel"/>
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/></w:lvl>
          </w:abstractNum>
          <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
          <w:numIdMacAtCleanup w:val="5"/>
        </w:numbering>
        """
        pkg.setBinaryPart("/word/numbering.xml", contentType: WordContentTypes.numbering, data: Data(macNumXML.utf8))
        let loFnXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:footnotes xmlns:w="\(WordNamespaces.w)">
          <w:footnote w:type="separator" w:id="0"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>
          <w:footnote w:type="continuationSeparator" w:id="1">
            <w:p><w:r><w:continuationSeparator/></w:r></w:p>
          </w:footnote>
          <w:footnote w:id="0"><w:p><w:r><w:t>LO Zero Footnote</w:t></w:r></w:p></w:footnote>
        </w:footnotes>
        """
        pkg.setBinaryPart("/word/footnotes.xml", contentType: WordContentTypes.footnotes, data: Data(loFnXML.utf8))
        _ = pkg.addRelationship(
            from: "/word/document.xml", type: WordRelationshipTypes.footnotes, target: "footnotes.xml"
        )

        var doc = try WordDocument(data: pkg.serialize())
        #expect(doc.footnotes.map(\.id) == [0])
        doc.append(.listItem("Added Numbered", kind: .numbered, level: 0, restartsNumbering: true))
        doc.footnotes.append(WordNote(id: 1, text: "Added Footnote 1"))
        doc.append(.paragraph(WordParagraph(content: [
            .footnoteReference(0),
            .footnoteReference(1),
            .revision(WordInlineRevision(
                id: 3, type: .insertion, author: "LO",
                content: [.text(WordRun("Rev"))]
            ))
        ])))
        doc.comments.append(WordComment(id: 1, author: "LO", text: "Cmt"))

        let outBytes = try doc.data()
        try Self.dumpForXSD(outBytes, name: "numbering_and_lo_notes.docx")
        let outPkg = try OPCPackage(data: outBytes)

        let numRoot = try #require(outPkg.xmlPart("/word/numbering.xml")?.root)
        let numTags = numRoot.elementChildren.map(\.localName)
        let lastAbs = try #require(numTags.lastIndex(of: "abstractNum"))
        let firstNum = try #require(numTags.firstIndex(of: "num"))
        let lastNum = try #require(numTags.lastIndex(of: "num"))
        let cleanupIdx = try #require(numTags.firstIndex(of: "numIdMacAtCleanup"))
        #expect(lastAbs < firstNum && lastNum < cleanupIdx)

        let fnRoot = try #require(outPkg.xmlPart("/word/footnotes.xml")?.root)
        let fnIDs = fnRoot.children(localName: "footnote").compactMap { $0.attribute(localName: "id") }
        #expect(Set(fnIDs).count == fnIDs.count)

        let docXML = String(decoding: try #require(outPkg.partData("/word/document.xml")), as: UTF8.self)
        let cmtXML = String(decoding: try #require(outPkg.partData("/word/comments.xml")), as: UTF8.self)
        #expect(!docXML.contains("w:date"))
        #expect(!cmtXML.contains("w:date"))
        // What LibreOffice writes for an unknown date.
        #expect(WordTimestamp("0-00-00T00:00:00Z") == nil)
    }

    @Test func ommlParserNaryDelimitersBoundedDepthSTCharMathMLAndLaTeX() throws {
        let argmax = WordMath(latex: #"\operatorname{argmax}_{x} f(x)"#)
        #expect(argmax.latex() == #"\operatorname{argmax}_{x} f\left(x\right)"#)
        let bareOp = WordMath(latex: #"\operatorname{argmax}_{x}"#)
        #expect(bareOp.latex() == #"\operatorname{argmax}_{x}"#)

        let sinSq = WordMath(latex: #"\sin^2 x + \cos^2 x = 1"#)
        #expect(sinSq.latex() == #"\sin^{2}{x}+\cos^{2}{x}=1"#)
        #expect(sinSq.mathML().contains("<msup><mi mathvariant=\"normal\">sin</mi><mn>2</mn></msup>"))

        let sumParen = WordMath(latex: #"\sin(\sum_{k=1}^{n} x_k) + 1"#)
        #expect(sumParen.text == "sin(∑_(k=1)^(n) x_k)+1")

        let deepLatex = String(repeating: "\\frac{", count: 500) + "x" + String(repeating: "}{y}", count: 500)
        let deepNodes = OMMLLaTeXParser.parse(deepLatex)
        #expect(!deepNodes.isEmpty)

        let mixedMML = WordMath("2x+1").mathML()
        #expect(mixedMML.contains("<mn>2</mn><mi>x</mi><mo>+</mo><mn>1</mn>"))

        #expect(WordMath(latex: #"\cancel{x}"#).latex() == #"\cancel{x}"#)
        #expect(WordMath(latex: #"\bcancel{x}"#).latex() == #"\bcancel{x}"#)
        #expect(WordMath(latex: #"\xcancel{x}"#).latex() == #"\xcancel{x}"#)
        #expect(WordMath(latex: #"\boxed{x}"#).latex() == #"\boxed{x}"#)
        let specialText = WordMath(nodes: [.normalText("100% $5 & #1_a")])
        #expect(specialText.latex() == ##"\text{100\% \$5 \& \#1\_a}"##)

        let schemaNodes: [OMMLNode] = [
            Self.ommlLaTeXArrows(),
            .accent(character: #"\hat"#, base: []),
            .delimiter(open: "||", close: "||", separator: "||", elements: []),
            .matrix(rows: [[]]),
            .equationArray(equations: [])
        ]
        let mathDoc = WordDocument(blocks: [.paragraph(WordParagraph(content: [
            .math(WordMath(nodes: schemaNodes, isDisplay: true))
        ]))])
        let mathBytes = try mathDoc.data()
        try Self.dumpForXSD(mathBytes, name: "omml_schema.docx")
        let xmlStr = String(
            decoding: try #require(OPCPackage(data: mathBytes).partData("/word/document.xml")),
            as: UTF8.self
        )
        #expect(!xmlStr.contains("m:val=\"uparrow\""))
        #expect(!xmlStr.contains("m:val=\"||\""))
    }

    @Test func atomicRepeatedTableHeaderWithFootnotesAndInheritedTableBandSize() throws {
        let tallLines = (1...42).map { "Row1 Line \($0)" }.joined(separator: "\n")
        let doc = WordDocument(
            blocks: [
                .paragraph("Intro 1"),
                .paragraph("Intro 2"),
                .paragraph("Intro 3"),
                .paragraph("Intro 4"),
                .table(WordTable(rows: [
                    WordTableRow(cells: [WordTableCell("REPEATED_HDR")], isHeader: true),
                    WordTableRow(cells: [
                        WordTableCell(blocks: [.paragraph(WordParagraph(content: [
                            .text(WordRun(tallLines)),
                            .footnoteReference(1)
                        ]))])
                    ])
                ]))
            ],
            footnotes: [
                WordNote(id: 1, text: String(repeating: "Footnote text reserving bottom space. ", count: 4))
            ]
        )
        let pages = try doc.allPages()
        #expect(pages.count >= 2)
        for page in pages {
            let texts = page.elements.compactMap { el -> String? in
                guard case .textBox(let tb) = el else { return nil }
                let s = tb.text.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
            if texts.contains("REPEATED_HDR") {
                #expect(texts.contains { $0.contains("Row1 Line") })
            }
        }

        var sheet = WordResolvedStyleSheet()
        var parent = WordResolvedTableStyle(styleID: "ParentTbl", rowBandSize: 2, colBandSize: 3)
        parent.conditions[.band1Horz] = WordResolvedTableCondition(shadingColor: "AA0000")
        parent.conditions[.band2Horz] = WordResolvedTableCondition(shadingColor: "00AA00")
        let child = WordResolvedTableStyle(styleID: "ChildTbl", basedOn: "ParentTbl")
        sheet.tableStylesByID["ParentTbl"] = parent
        sheet.tableStylesByID["ChildTbl"] = child
        let resolved = try #require(sheet.resolvedTableStyle(for: "ChildTbl"))
        #expect(resolved.rowBandSize == 2)
        #expect(resolved.colBandSize == 3)
    }

    @Test func templateScopingRubyPhoneticOrphanCommentPartsRevisionsAndSDTs() throws {
        var template = WordDocument(
            blocks: [
                .paragraph("Unclosed {{OPEN_ONLY"),
                .paragraph("Closed ONLY_CLOSE}} and {{BODY_KEY}}"),
                .paragraph(WordParagraph(content: [
                    .ruby(WordRuby(base: "{{RUBY_B}}", phonetic: "{{  RUBY_RT  }}"))
                ])),
                .table(WordTable([["Cell1 {{UNCLOSED", "CLOSED}} {{CELL_KEY}}"]]))
            ],
            header: [.paragraph("Hdr {{HDR_KEY}}")]
        )
        #expect(template.placeholders() == ["{{HDR_KEY}}", "{{BODY_KEY}}", "{{  RUBY_RT  }}", "{{RUBY_B}}", "{{CELL_KEY}}"])
        template.replaceText(["{{HDR_KEY}}": "H", "{{BODY_KEY}}": "B", "{{  RUBY_RT  }}": "かな", "{{RUBY_B}}": "漢字"])
        let full = template.plainText(options: PlainTextOptions(
            includesHeadersAndFooters: true, showsRubyInParentheses: true
        ))
        #expect(full.contains("漢字(かな)"))

        let sdtShape = WordContentControlInfo(id: 501, alias: "ShapeSDT", tag: "shape_sdt", kind: .plainText)
        let sdtFooter = WordContentControlInfo(id: 502, alias: "FtrSDT", tag: "ftr_sdt", kind: .plainText)
        let sdtNote = WordContentControlInfo(id: 503, alias: "FnSDT", tag: "fn_sdt", kind: .plainText)
        var revDoc = WordDocument(
            blocks: [.paragraph(WordParagraph(content: [
                .shape(WordShape(width: 100, height: 40, textBlocks: [
                    .paragraph(WordParagraph(
                        content: [
                            .text(WordRun("InShape", contentControl: sdtShape)),
                            .revision(WordInlineRevision(
                                id: 1, type: .insertion, author: "A", content: [.text(WordRun("ShapeIns"))]
                            ))
                        ]
                    ))
                ])),
                .footnoteReference(1)
            ]))],
            footer: [.paragraph(WordParagraph(
                content: [
                    .text(WordRun("InFooter", contentControl: sdtFooter)),
                    .revision(WordInlineRevision(
                        id: 2, type: .deletion, author: "B", content: [.text(WordRun("FtrDel"))]
                    ))
                ]
            ))],
            footnotes: [WordNote(id: 1, blocks: [.paragraph(WordParagraph(
                content: [
                    .text(WordRun("InNote", contentControl: sdtNote)),
                    .revision(WordInlineRevision(
                        id: 3, type: .insertion, author: "C", content: [.text(WordRun("NoteIns"))]
                    ))
                ]
            ))])]
        )
        #expect(revDoc.revisions.count == 3)
        #expect(Set(revDoc.contentControls.compactMap(\.tag)) == ["shape_sdt", "ftr_sdt", "fn_sdt"])
        try Self.dumpForXSD(try revDoc.data(), name: "headers_notes_revisions_sdts.docx")
        revDoc.acceptAllRevisions()
        #expect(revDoc.revisions.isEmpty)

        try Self.verifyMacCommentExtensionCleanup()
    }
}

private extension WordExportAndLayoutRegressionTests {
    static func ommlLaTeXArrows() -> OMMLNode {
        let parsed = OMMLLaTeXParser.parse(#"\left\uparrow x \right\downarrow + \left\lbrack y \right\rbrack"#)
        return .box(isBordered: false, base: parsed)
    }

    static func verifyMacCommentExtensionCleanup() throws {
        var pkg = try OPCPackage(data: WordDocument(
            blocks: [.paragraph("Body")],
            comments: [WordComment(id: 1, author: "Author", text: "Hello")]
        ).data())
        for (extPart, relSuffix) in [
            ("/word/commentsExtended.xml", "http://schemas.microsoft.com/office/2011/relationships/commentsExtended"),
            ("/word/commentsIds.xml", "http://schemas.microsoft.com/office/2016/09/relationships/commentsIds"),
            ("/word/commentsExtensible.xml", "http://schemas.microsoft.com/office/2018/08/relationships/commentsExtensible"),
            ("/word/people.xml", "http://schemas.microsoft.com/office/2011/relationships/people")
        ] {
            pkg.setBinaryPart(extPart, contentType: "application/xml", data: Data("<root/>".utf8))
            _ = pkg.addRelationship(
                from: "/word/document.xml",
                type: relSuffix,
                target: String(extPart.dropFirst("/word/".count))
            )
        }
        var doc = try WordDocument(data: pkg.serialize())
        doc.comments.removeAll()
        doc.append(.paragraph("Updated"))
        let cleanedBytes = try doc.data()
        try dumpForXSD(cleanedBytes, name: "comments_cleaned.docx")
        let cleanedPkg = try OPCPackage(data: cleanedBytes)
        #expect(!cleanedPkg.hasPart("/word/comments.xml"))
        #expect(!cleanedPkg.hasPart("/word/commentsExtended.xml"))
        #expect(!cleanedPkg.hasPart("/word/commentsIds.xml"))
        #expect(!cleanedPkg.hasPart("/word/commentsExtensible.xml"))
        #expect(!cleanedPkg.hasPart("/word/people.xml"))
    }

    static func dumpForXSD(_ data: Data, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["SWIFTOFFICE_DOCX_XSD_DIR"], !dir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try data.write(to: dirURL.appendingPathComponent(name))

        let fixDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("SwiftOfficeTests/Fixtures")
        for fixture in ["ms_word_mac.docx", "python_docx.docx", "iwork_pages.docx"] {
            let outURL = dirURL.appendingPathComponent("rt_\(fixture)")
            guard !FileManager.default.fileExists(atPath: outURL.path),
                  FileManager.default.fileExists(atPath: fixDir.appendingPathComponent(fixture).path) else {
                continue
            }
            var loaded = try WordDocument(contentsOf: fixDir.appendingPathComponent(fixture))
            loaded.comments.removeAll()
            loaded.append(.listItem("RoundTrip Check", kind: .numbered, level: 0, restartsNumbering: true))
            loaded.append(.paragraph(WordParagraph(content: [
                .math(WordMath(latex: #"\operatorname{argmax}_{x} f(x) + \left\uparrow x \right\downarrow"#))
            ])))
            try loaded.write(to: outURL)
        }
    }
}

@Test func tableGridAndHTMLBoundaries() throws {
    var doc = WordDocument()
    let cellA = WordTableCell("Alpha")
    let cellB = WordTableCell("Beta")
    doc.append(.table(WordTable(rows: [WordTableRow(cells: [cellA, cellB])])))
    let pkgBytes = try doc.data()
    let archive = try ZIPArchive(data: pkgBytes)
    let xmlData = try #require(archive["word/document.xml"])
    let xmlText = String(decoding: xmlData, as: UTF8.self)
    #expect(xmlText.contains("<w:tblGrid>"))
    let htmlText = try doc.html()
    #expect(htmlText.contains("<table"))
}
