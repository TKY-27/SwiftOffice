import Foundation
import Testing
@testable import SwiftDOCX
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX
@testable import SwiftXLSX

@Suite("Archive, compound file, XML and encryption regressions")
struct ContainerRegressionTests {
    @Test("Empty DEFLATE archive entry, PureDeflate trailing-byte rejection, and Adler-32 empty reduction")
    func emptyDeflateTrailingByteAndAdler32() throws {
        let emptyZlib = PureDeflateCodec.zlibCompress(Data())
        #expect(try PureDeflateCodec.zlibDecompress(emptyZlib) == Data())

        let payload = Data("DeflateCheck".utf8)
        let rawDeflate = PureDeflateCodec.deflate(payload)
        #expect(try PureDeflateCodec.inflate(rawDeflate) == payload)
        #expect(throws: OfficeError.self) {
            _ = try PureDeflateCodec.inflate(rawDeflate + Data([0x99]))
        }

        let emptyAdler = Data().withUnsafeBytes { PureAdler32.checksum($0, initial: 0xFFFF_FFFF) }
        #expect(emptyAdler == ((14 << 16) | 14))

        let archive = ZIPArchive(entries: [
            ZIPEntry(path: "empty.xml", data: Data(), compress: true),
            ZIPEntry(path: "hello.txt", data: payload, compress: true)
        ])
        let serialized = try archive.serialize()
        let reopened = try ZIPArchive(data: serialized)
        #expect(try reopened.entries[0].decodedData() == Data())
        #expect(try reopened.entries[1].decodedData() == payload)

        let streaming = try StreamingZIPArchive(data: serialized)
        #expect(try streaming.readAllData(path: "/empty.xml") == Data())
        #expect(try streaming.readAllData(path: "/hello.txt") == payload)

        let zip64Bytes = try archive.serialize(forceZIP64: true)
        let streaming64 = try StreamingZIPArchive(data: zip64Bytes)
        #expect(try streaming64.readAllData(path: "/empty.xml") == Data())
        #expect(try streaming64.readAllData(path: "/hello.txt") == payload)
    }

    @Test("[MS-CFB] Unicode Uppercase sibling distinctness (ſ/s, ı/i) and prohibited character rejection")
    func cfbSiblingDistinctnessAndProhibitedChars() throws {
        var cfb = CFBContainer()
        cfb.setStream(Data([0x11]), atPath: "ſ")
        cfb.setStream(Data([0x22]), atPath: "s")
        cfb.setStream(Data([0x33]), atPath: "ı")
        cfb.setStream(Data([0x44]), atPath: "i")
        let roundTripped = try CFBContainer(data: try cfb.serialize())
        #expect(roundTripped.streamData(atPath: "ſ") == Data([0x11]))
        #expect(roundTripped.streamData(atPath: "s") == Data([0x22]))
        #expect(roundTripped.streamData(atPath: "ı") == Data([0x33]))
        #expect(roundTripped.streamData(atPath: "i") == Data([0x44]))

        var illegal = CFBContainer()
        illegal.setStream(Data([0x01]), atPath: "bad:stream")
        #expect(throws: OfficeError.self) {
            _ = try illegal.serialize()
        }
    }

    @Test("OPC .NET percent-encoded %20 part paths and //evil.com internal target guard")
    func opcPercentEncodedPathsAndDoubleSlashGuard() throws {
        let ctXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
        </Types>
        """
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://example.com/rel" Target="folder/my%20part.xml"/>
          <Relationship Id="rId2" Type="http://example.com/ext" Target="//evil.com/leak.xml"/>
        </Relationships>
        """
        let zip = ZIPArchive(entries: [
            ZIPEntry(path: "[Content_Types].xml", data: Data(ctXML.utf8)),
            ZIPEntry(path: "_rels/.rels", data: Data(relsXML.utf8)),
            ZIPEntry(path: "folder/my%20part.xml", data: Data("<ok/>".utf8))
        ])
        let pkg = try OPCPackage(data: try zip.serialize())
        #expect(pkg.hasPart("/folder/my part.xml"))
        let rootRels = pkg.relationships(for: "/")
        let r1 = try #require(rootRels.first { $0.id == "rId1" })
        let r2 = try #require(rootRels.first { $0.id == "rId2" })
        #expect(OPCPackage.resolveInternalTarget(of: r1, relativeTo: "/") == "/folder/my part.xml")
        #expect(OPCPackage.resolveInternalTarget(of: r2, relativeTo: "/") == nil)
    }

    @Test("XML UTF-16LE/BE decoding, <!DOCTYPE rejection, inline inter-element space, and nested mc:AlternateContent")
    func xmlUTF16DoctypeInlineSpaceAndNestedMC() throws {
        let xmlText = "<?xml version=\"1.0\"?><root>明石市</root>"
        var leBytes: [UInt8] = [0xFF, 0xFE]
        var beBytes: [UInt8] = [0xFE, 0xFF]
        for u in xmlText.utf16 {
            leBytes.append(UInt8(u & 0xFF))
            leBytes.append(UInt8(u >> 8))
            beBytes.append(UInt8(u >> 8))
            beBytes.append(UInt8(u & 0xFF))
        }
        #expect(try XMLTreeParser.parse(Data(leBytes)).root.textContent == "明石市")
        #expect(try XMLTreeParser.parse(Data(beBytes)).root.textContent == "明石市")

        #expect(throws: OfficeError.self) {
            _ = try XMLTreeParser.parse(Data("<?xml version=\"1.0\"?><!DOCTYPE a><a/>".utf8))
        }

        let inlineDoc = try XMLTreeParser.parse("<p>\n  <b>Hello</b> <i>world</i>\n</p>")
        let rendered = inlineDoc.root.children.map { node -> String in
            switch node {
            case .text(let s): return s
            case .element(let el): return el.textContent
            }
        }.joined()
        #expect(rendered == "Hello world")

        let mcNS = "http://schemas.openxmlformats.org/markup-compatibility/2006"
        let nestedMC = """
        <root xmlns:mc="\(mcNS)">
          <mc:AlternateContent>
            <mc:Choice Requires="unknown1"><bad/></mc:Choice>
            <mc:Fallback>
              <mc:AlternateContent>
                <mc:Choice Requires="unknown2"><bad2/></mc:Choice>
                <mc:Fallback><good val="ok"/></mc:Fallback>
              </mc:AlternateContent>
            </mc:Fallback>
          </mc:AlternateContent>
        </root>
        """
        let parsedMC = try XMLTreeParser.parse(nestedMC)
        let resolvedMC = MarkupCompatibility.unwrap(parsedMC.root)
        #expect(resolvedMC.first?.firstChild(localName: "good")?.attribute(localName: "val") == "ok")
    }

    @Test("OOXMLCrypto refuses a changed spinCount, SharedAtomicFileWriter symlink refusal, vt:ui8 UInt64.max & +09: date")
    func cryptoSpinCountAtomicSymlinkPropertiesAndAhoCorasick() throws {
        let validEnc = try OfficeDocument(WordDocument(blocks: [.paragraph("Sec")])).data(password: "Pass!123")
        var encCFB = try CFBContainer(data: validEnc)
        if let info = encCFB.streamData(atPath: "EncryptionInfo"),
           let str = String(data: info.dropFirst(8), encoding: .utf8) {
            let zeroSpin = str.replacingOccurrences(of: "spinCount=\"100000\"", with: "spinCount=\"0\"")
            encCFB.setStream(info.prefix(8) + Data(zeroSpin.utf8), atPath: "EncryptionInfo")
            let badBytes = try encCFB.serialize()
            #expect(throws: OfficeError.self) {
                _ = try OOXMLCrypto.decrypt(badBytes, password: "Pass!123")
            }
        }

        var stdInfo: [UInt8] = [4, 0, 2, 0, 0x24, 0, 0, 0, 32, 0, 0, 0] + [UInt8](repeating: 0, count: 32)
        stdInfo += [16, 0, 0, 0] + [UInt8](repeating: 0, count: 32) + [20, 0, 0, 0] + [UInt8](repeating: 0, count: 32)
        var stdCFB = CFBContainer()
        stdCFB.setStream(Data(stdInfo), atPath: "EncryptionInfo")
        stdCFB.setStream(Data(repeating: 0, count: 24), atPath: "EncryptedPackage")
        let stdMeta = try OOXMLCrypto.inspect(try stdCFB.serialize())
        #expect(stdMeta.scheme == .standard && stdMeta.keyBits == 128)

        #if !os(WASI) // The library saves no files there.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("so-w1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let realTarget = tmpDir.appendingPathComponent("real.txt")
        let linkURL = tmpDir.appendingPathComponent("link.txt")
        try Data("KEEP".utf8).write(to: realTarget)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: realTarget)
        #expect(throws: OfficeError.self) {
            try SharedAtomicFileWriter.write(Data("OVERWRITE".utf8), to: linkURL)
        }
        #expect(try Data(contentsOf: realTarget) == Data("KEEP".utf8))
        #endif

        var doc = WordDocument(blocks: [.paragraph("Props")])
        doc.properties.customProperties["MaxU64"] = .unsignedInteger(UInt64.max)
        let reloaded = try WordDocument(data: try doc.data())
        #expect(reloaded.properties.customProperties["MaxU64"] == .unsignedInteger(UInt64.max))

        var pkg = try OPCPackage(data: reloaded.data())
        let badCore = """
        <?xml version="1.0" encoding="UTF-8"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
          xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
          <dcterms:created xsi:type="dcterms:W3CDTF">2026-12-15T10:00:00+09:</dcterms:created>
        </cp:coreProperties>
        """
        pkg.setBinaryPart("/docProps/core.xml", contentType: OPCContentTypes.coreProperties, data: Data(badCore.utf8))
        let reparsedBadDate = try WordDocument(data: try pkg.serialize())
        #expect(reparsedBadDate.properties.created == nil)

        let prefixA = String(repeating: "A", count: 4_000)
        let haystack = String(repeating: "A", count: 40_000) + " end caf\u{0065}\u{0301}"
        var tmplDoc = WordDocument(blocks: [.paragraph(haystack)])
        let start = Date()
        let count = tmplDoc.replaceText([prefixA + "B": "NO", "caf\u{00E9}": "tea"])
        #expect(Date().timeIntervalSince(start) < 2.0)
        #expect(count == 1 && tmplDoc.plainText().contains("tea"))
    }
}

@Suite("Sanitizer, signature, OpenDocument and legacy import regressions")
struct SanitizerAndLegacyRegressionTests {
    @Test("CDR blocks relative external rels, ppaction://program, [1]ExtTable[Col1], split/tab DDE/DATABASE & hlinkHover")
    func sanitizerBlocksDisguisedExternalTargets() throws {
        var word = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [
                .text(WordRun("Rel", hyperlink: "../payload.docx")),
                .field(WordField(kind: .custom("DDE\tSvc Topic"), cachedResult: "Safe1")),
                .field(WordField(kind: .custom("DATABASE \\d \"https://evil.invalid/db.mdb\""), cachedResult: "Safe2"))
            ]))
        ])
        var wPkg = try OPCPackage(data: word.data())
        let settingsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:attachedTemplate r:id="rIdTmpl"/>
        </w:settings>
        """
        wPkg.setBinaryPart(
            "/word/settings.xml",
            contentType: "application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml",
            data: Data(settingsXML.utf8)
        )
        wPkg.addRelationship(
            from: "/word/settings.xml",
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/attachedTemplate",
            target: "https://evil.invalid/t.dotm",
            isExternal: true,
            preferredId: "rIdTmpl"
        )
        word = try WordDocument(data: try wPkg.serialize())
        for profile in [SanitizeOptions.strict, .maximum] {
            let (clean, _) = try OfficeDocument(word).sanitized(options: profile)
            let insp = try OfficeDocument.inspect(data: try clean.data())
            #expect(insp.externalTargets.isEmpty)
        }

        var sheet = Worksheet(name: "Main")
        sheet["A1"] = Cell(.blank, formula: "[1]ExtTable[Col1]")
        sheet["A2"] = Cell(.text("Rel"), hyperlink: "evil.hta")
        var hidden = Worksheet(name: "Hidden", rows: [["Secret"]])
        hidden.visibility = .hidden
        let book = Workbook(sheets: [sheet, hidden], definedNames: ["ExtDef": "[1]ExtTable[ColA]"])
        for profile in [SanitizeOptions.strict, .maximum] {
            let (clean, rep) = try OfficeDocument(book).sanitized(options: profile)
            #expect(rep.removedExternalLinks >= 3 && rep.removedHiddenItems >= 1)
            let insp = try OfficeDocument.inspect(data: try clean.data())
            #expect(insp.externalTargets.isEmpty)
        }

        let slide = Slide(elements: [
            .shape(AutoShape(.rectangle, text: TextBody("Act"), hyperlink: .url("ppaction://program"))),
            .textBox(TextBox(TextBody("Rel"), hyperlink: .url("../deck.ppsx")))
        ])
        var pPkg = try OPCPackage(data: Presentation(slides: [slide]).data())
        let s1Raw = try #require(pPkg.partData("/ppt/slides/slide1.xml"))
        let s1Str = try #require(String(data: s1Raw, encoding: .utf8))
        let withHover = s1Str.replacingOccurrences(
            of: "<a:t>Act</a:t>",
            with: "<a:rPr><a:hlinkHover r:id=\"rIdHover\"/></a:rPr><a:t>Act</a:t>"
        )
        #expect(withHover.contains("hlinkHover"))
        pPkg.setBinaryPart(
            "/ppt/slides/slide1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.presentationml.slide+xml",
            data: Data(withHover.utf8)
        )
        pPkg.addRelationship(
            from: "/ppt/slides/slide1.xml",
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink",
            target: "https://evil.invalid/hover",
            isExternal: true,
            preferredId: "rIdHover"
        )
        let hoverPres = try Presentation(data: try pPkg.serialize())
        for profile in [SanitizeOptions.strict, .maximum] {
            let (clean, rep) = try OfficeDocument(hoverPres).sanitized(options: profile)
            #expect(rep.removedExternalLinks >= 2)
            let cleanBytes = try clean.data()
            let insp = try OfficeDocument.inspect(data: cleanBytes)
            #expect(insp.externalTargets.isEmpty)
            let cleanZip = try ZIPArchive(data: cleanBytes)
            let cleanS1 = try #require(cleanZip.entries.first { $0.path == "ppt/slides/slide1.xml" }).decodedData()
            #expect(!String(decoding: cleanS1, as: UTF8.self).contains("hlinkHover"))
        }
    }

    @Test("XML-DSig rejects expired/1024-bit certs, unsigned sheet2.xml, DER-in-ECDSA, bogus URIs & accepts [RootCA, Leaf]")
    func xmlDSigChainExpiryKeySizeUnsignedSheetAndRawECDSA() throws {
        #expect(XMLDSigCryptoVerifier.SignatureScheme(algorithmURI: "https://evil.invalid/#rsa-sha256") == nil)
        #expect(
            XMLDSigCryptoVerifier.SignatureScheme(
                algorithmURI: "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"
            ) != nil
        )

        let twoSheets = try Workbook(sheets: [
            Worksheet(name: "S1", rows: [["A"]]),
            Worksheet(name: "S2", rows: [["B"]])
        ]).data()
        var zip = try ZIPArchive(data: twoSheets)
        let wbRaw = try #require(zip.entries.first { $0.path == "xl/workbook.xml" }).decodedData()
        let s1Raw = try #require(zip.entries.first { $0.path == "xl/worksheets/sheet1.xml" }).decodedData()
        let wbDig = Data(OfficeCryptoPrimitives.hash(.sha256, wbRaw)).base64EncodedString()
        let s1Dig = Data(OfficeCryptoPrimitives.hash(.sha256, s1Raw)).base64EncodedString()
        let partialSig = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Signature xmlns="http://www.w3.org/2000/09/xmldsig#">
          <SignedInfo>
            <CanonicalizationMethod Algorithm="http://www.w3.org/TR/2001/REC-xml-c14n-20010315"/>
            <SignatureMethod Algorithm="http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"/>
            <Reference URI="/xl/workbook.xml">
              <DigestMethod Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"/>
              <DigestValue>\(wbDig)</DigestValue>
            </Reference>
            <Reference URI="/xl/worksheets/sheet1.xml">
              <DigestMethod Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"/>
              <DigestValue>\(s1Dig)</DigestValue>
            </Reference>
          </SignedInfo>
          <SignatureValue>AAAA</SignatureValue>
          <KeyInfo><X509Data><X509Certificate>AAAA</X509Certificate></X509Data></KeyInfo>
        </Signature>
        """
        zip.entries.append(ZIPEntry(path: "_xmlsignatures/sig1.xml", data: Data(partialSig.utf8)))
        let rep = try OfficeDocument.inspect(data: try zip.serialize())
        #expect(rep.verifiedSignatureDigests == 2 && rep.verifiedSignatures == 0 && rep.failedSignatures == 1)

        let derFake: [UInt8] = [0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01]
        let dummyKey = X509PublicKey.ecP256(qx: [UInt8](repeating: 1, count: 32), qy: [UInt8](repeating: 2, count: 32))
        #expect(!XMLDSigCryptoVerifier.verify(
            signedBytes: Data("x".utf8),
            signatureBytes: derFake,
            algorithmURI: "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256",
            publicKey: dummyKey
        ))

        let rsa1024 = X509PublicKey.rsa(modulus: [0x80] + [UInt8](repeating: 1, count: 127), exponent: [1, 0, 1])
        #expect(!XMLDSigCryptoVerifier.verify(
            signedBytes: Data("x".utf8),
            signatureBytes: [UInt8](repeating: 0, count: 128),
            algorithmURI: "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256",
            publicKey: rsa1024
        ))

        let rootB64 = "MIIBZTCCAQqgAwIBAgIUQaXCctIrUytl87tNLH3OqoxbCQMwCgYIKoZIzj0EAwIwGDEWMBQGA1UEAwwNV2F2ZTUgUm9vdCBDQTAe"
            + "Fw0yNjEyMTQyMjI4NTlaFw0zNjEyMTEyMjI4NTlaMBgxFjAUBgNVBAMMDVdhdmU1IFJvb3QgQ0EwWTATBgcqhkjOPQIBBggqhkjO"
            + "PQMBBwNCAAQ+CdOhVnd8mtcfzQkWdnYZ6yuz/vRbUF/ktrOlz1qyDieTHvY3p/PSPWUDFryp9F4CcugM4C3N7dBGR4T5Yx+nozIw"
            + "MDAdBgNVHQ4EFgQUHKbPyOwRtPM6Lsx0VcGtgKfW0sMwDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNJADBGAiEAhLtleVe8"
            + "/NA+drllXj7lSzAyOIDsQcYMO+ZZcjVdp1sCIQCq35VhQUsFWUepuT9UopFrZal7RJz+JCBQV+EDYLIgAQ=="
        let leafB64 = "MIIBPDCB4qADAgECAhRoQOQvx8ettoGtgbXuqG/wLB0QPTAKBggqhkjOPQQDAjAYMRYwFAYDVQQDDA1XYXZlNSBSb290IENBMB4X"
            + "DTI2MTIxNDIyMjg1OVoXDTM2MTIxMTIyMjg1OVowFTETMBEGA1UEAwwKV2F2ZTUgTGVhZjBZMBMGByqGSM49AgEGCCqGSM49AwEH"
            + "A0IABHCBUX9PqgiBVahn1YCGeGF6Qq7YgP2dXgR5AguewFdOoEX24XxLd3FkBApDTFtsvGTOQAZypakFZXTkW1JteHCjDTALMAkG"
            + "A1UdEwQCMAAwCgYIKoZIzj0EAwIDSQAwRgIhAKLoZx/9PMvtKOxzkQfPQhqaKlonwABXc9erGM+pMRkVAiEA60FsA7Z+2QVQRI4m"
            + "m3ndoax1D1nCkl+CruTWJLpesiQ="
        let rootDER = Array(try #require(Data(base64Encoded: rootB64)))
        let leafDER = Array(try #require(Data(base64Encoded: leafB64)))
        let ref2027 = Date(timeIntervalSince1970: 1_800_000_000)
        let leafRootFirst = X509CertificateParser.parseVerifiedLeaf(from: [rootDER, leafDER], referenceDate: ref2027)
        let leafLeafFirst = X509CertificateParser.parseVerifiedLeaf(from: [leafDER, rootDER], referenceDate: ref2027)
        #expect(leafRootFirst?.subjectCommonName == "Wave5 Leaf" && leafLeafFirst?.subjectCommonName == "Wave5 Leaf")
        #expect(X509CertificateParser.parseVerifiedLeaf(from: [leafDER], referenceDate: ref2027) == nil)
        let expiredDate = Date(timeIntervalSince1970: 2_300_000_000)
        #expect(X509CertificateParser.parseVerifiedLeaf(from: [rootDER, leafDER], referenceDate: expiredDate) == nil)
    }

    @Test("ODF 1.3 round-trip: comments, footnotes, vertical merges, hidden sheets, dates, A:A formulas & custom shapes")
    func odf13ConformanceAndFidelityRoundTrip() throws {
        let word = WordDocument(
            blocks: [
                .paragraph(WordParagraph(content: [
                    .text(WordRun("BodyText")),
                    .footnoteReference(1),
                    .commentReference(1)
                ])),
                .table(WordTable(rows: [
                    WordTableRow(cells: [
                        WordTableCell(blocks: [.paragraph("MergedTop")], verticalMerge: .restart),
                        WordTableCell(blocks: [.paragraph("R1C2")])
                    ]),
                    WordTableRow(cells: [
                        WordTableCell(blocks: [.paragraph("")], verticalMerge: .continue),
                        WordTableCell(blocks: [.paragraph("R2C2")])
                    ])
                ]))
            ],
            footnotes: [WordNote(id: 1, blocks: [.paragraph("FootnoteBody")])],
            comments: [WordComment(id: 1, author: "Alice", blocks: [.paragraph("SecretComment")])]
        )
        let odtBytes = try OpenDocumentCodec.writeWordDocument(word)
        let odtZip = try ZIPArchive(data: odtBytes)
        let odtContent = String(decoding: try #require(odtZip.entries.first { $0.path == "content.xml" }).decodedData(), as: UTF8.self)
        #expect(odtContent.contains("office:version=\"1.3\""))
        let rtWord = try OpenDocumentCodec.readWordDocument(from: odtZip)
        #expect(rtWord.plainText() == "BodyText\nMergedTop\tR1C2\n\tR2C2")
        #expect(rtWord.comments.count == 1 && rtWord.footnotes.count == 1)
        #expect(rtWord.tables[0].rows[0].cells[0].verticalMerge == .restart)
        #expect(rtWord.tables[0].rows[1].cells[0].verticalMerge == .continue)

        var visSheet = Worksheet(name: "Vis", definedNames: ["LocalRate": "0.05"])
        visSheet["A1"] = 10
        visSheet["B1"] = Cell(.blank, formula: "SUM(A:A)")
        visSheet["C1"] = Cell(.date(Date(timeIntervalSince1970: 1_797_292_800)))
        var hidSheet = Worksheet(name: "Hid", rows: [["Secret"]])
        hidSheet.visibility = .hidden
        let odsBytes = try OpenDocumentCodec.writeWorkbook(Workbook(sheets: [visSheet, hidSheet]))
        let odsZip = try ZIPArchive(data: odsBytes)
        let odsXML = String(decoding: try #require(odsZip.entries.first { $0.path == "content.xml" }).decodedData(), as: UTF8.self)
        #expect(!odsXML.contains("<table:table table:display=") && odsXML.contains("of:=SUM([.A:.A])"))
        let rtBook = try OpenDocumentCodec.readWorkbook(from: odsZip)
        #expect(rtBook.sheets[1].isHidden && rtBook.sheets[0].definedNames["LocalRate"] == "0.05")
        #expect(rtBook.sheets[0]["B1"]?.formula == "SUM(A:A)")
        if case .date = rtBook.sheets[0]["C1"]?.value {} else { Issue.record("Expected .date from office:date-value") }

        let tbl = SlideTable(headers: [], rows: [["OnlyRowCell"]], totalWidth: .pt(200))
        let grp = ShapeGroup(
            frame: .pt(x: 40, y: 150, width: 300, height: 100),
            elements: [.shape(AutoShape(.ellipse, frame: .pt(x: 50, y: 160, width: 120, height: 60), text: TextBody("EllipseTxt")))]
        )
        let deck = Presentation(slides: [Slide(
            title: "ODP13",
            elements: [.group(grp), .table(SlideTableElement(tbl, frame: .pt(x: 40, y: 280, width: 200, height: 50)))]
        )])
        let odpBytes = try OpenDocumentCodec.writePresentation(deck)
        let rtDeck = try OpenDocumentCodec.readPresentation(from: try ZIPArchive(data: odpBytes))
        let deckText = rtDeck.plainText()
        #expect(deckText.contains("EllipseTxt") && deckText.contains("OnlyRowCell"))
    }

    @Test("Legacy Binary out-of-bounds row/col throws OfficeError, XLSB 3-byte ID rejected, PPT dup shapes & Differ unique locs")
    func legacyBinaryBoundsAndSemanticDifferUniqueLocations() throws {
        func biffRec(_ id: UInt16, _ payload: [UInt8]) -> [UInt8] {
            let len = UInt16(payload.count)
            return [UInt8(id & 0xFF), UInt8(id >> 8), UInt8(len & 0xFF), UInt8(len >> 8)] + payload
        }
        let bofG = biffRec(0x0809, [0, 6, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0])
        let eof = biffRec(0x000A, [])
        let plyOff = UInt32(bofG.count + 12 + eof.count)
        let bound = biffRec(0x0085, [
            UInt8(plyOff & 0xFF), UInt8((plyOff >> 8) & 0xFF), 0, 0, 0, 0, 1, 0, 0x53
        ])
        let bofS = biffRec(0x0809, [0, 6, 0x10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0])
        let badRK = biffRec(0x027E, [0, 0, 0x20, 0x4E, 0, 0, 0, 0, 0, 0]) // col = 20000 (> 16384)
        var cfb = CFBContainer()
        cfb.setStream(Data(bofG + bound + eof + bofS + badRK + eof), atPath: "Workbook")
        let badXLS = try cfb.serialize()
        #expect(throws: OfficeError.self) {
            _ = try OfficeDocument(data: badXLS)
        }

        var xlsbStream = XLSBStreamReader(Data([0x93, 0x80, 0x00, 0x00])) // 3-byte varint record ID
        #expect(throws: OfficeError.self) {
            _ = try xlsbStream.nextRecord()
        }

        #expect(LegacyTextCodec.decode(Data([0x93, 0x41, 0x94, 0x80]), codePage: 1252) == "“A”€")

        func pptRec(_ verInst: UInt16, _ recType: UInt16, _ body: [UInt8]) -> [UInt8] {
            let len = UInt32(body.count)
            return [
                UInt8(verInst & 0xFF), UInt8(verInst >> 8), UInt8(recType & 0xFF), UInt8(recType >> 8),
                UInt8(len & 0xFF), UInt8((len >> 8) & 0xFF), UInt8((len >> 16) & 0xFF), UInt8((len >> 24) & 0xFF)
            ] + body
        }
        let txtBytes = Array("DUP_SHAPE".utf8)
        let spWithDupText = pptRec(0x000F, 0xF004, pptRec(0x000F, 0xF00D, pptRec(0x0000, 0x0FA8, txtBytes)))
        let spgrBody = pptRec(0x000F, 0xF003, spWithDupText + spWithDupText)
        let slideRec = pptRec(0x000F, 0x03EE, pptRec(0x000F, 0x040C, pptRec(0x000F, 0xF002, spgrBody)))
        var pptCFB = CFBContainer()
        pptCFB.setStream(Data(pptRec(0x000F, 0x03E8, slideRec)), atPath: "PowerPoint Document")
        let pptDoc = try OfficeDocument(data: try pptCFB.serialize())
        #expect(pptDoc.plainText().components(separatedBy: "DUP_SHAPE").count - 1 == 2)

        let diffDoc1 = OfficeDocument(WordDocument(blocks: [.paragraph("Keep"), .paragraph("Del1"), .paragraph("Del2")]))
        let diffDoc2 = OfficeDocument(WordDocument(blocks: [.paragraph("Keep"), .paragraph("Ins1")]))
        let diff = diffDoc1.diff(against: diffDoc2)
        let locs = diff.entries.map(\.path)
        #expect(Set(locs).count == locs.count && locs.count == 2)
    }
}

@Test func archiveAndSanitizerBoundaries() throws {
    let validZip = try ZIPArchive(entries: [
        ZIPEntry(path: "hello.txt", data: Data(repeating: 0x41, count: 64), compress: false)
    ]).serialize()
    var smallLimit = SecurityLimits.standard
    smallLimit.maxArchiveSize = 16
    do {
        _ = try ZIPArchive(data: validZip, limits: smallLimit)
        Issue.record("Expected limitExceeded for oversized valid ZIP archive")
    } catch let error {
        if case OfficeError.limitExceeded = error {
            // expected
        } else {
            Issue.record("Expected limitExceeded, got \(error)")
        }
    }

    var cfb = CFBContainer()
    cfb.setStream(Data([0xAA, 0xBB]), atPath: "EncryptedPackage")
    let cfbBytes = try cfb.serialize()
    let parsedCFB = try CFBContainer(data: cfbBytes)
    #expect(parsedCFB.streamData(atPath: "encryptedpackage") == Data([0xAA, 0xBB]))

    var canvas = try SoftwareCanvas(width: 4, height: 4, background: CanvasRGBA(r: 0, g: 0, b: 0, a: 255))
    canvas.fillRect(CanvasRect(x: 0, y: 0, width: 4, height: 4), color: CanvasRGBA(r: 200, g: 0, b: 0, a: 128))
    let rgba = canvas.toRGBABytes()
    #expect(rgba[0] >= 95 && rgba[0] <= 106)

    var word = WordDocument()
    word.sections[0].blocks.append(.paragraph(WordParagraph("ODF Stored Mimetype")))
    let officeDoc = OfficeDocument.word(word)
    let odtBytes = try officeDoc.convertData(to: "odt")
    #expect(odtBytes.count > 38)
    let compressionMethod = UInt16(odtBytes[8]) | (UInt16(odtBytes[9]) << 8)
    #expect(compressionMethod == 0)
    let odtArchive = try ZIPArchive(data: odtBytes)
    #expect(odtArchive["mimetype"] == Data("application/vnd.oasis.opendocument.text".utf8))

    let lhsSeq = ["A", "B", "C", "D", "E"]
    let rhsSeq = ["A", "X", "B", "Y", "D", "Z"]
    let editSteps = MyersLCS.align(lhsSeq, rhsSeq)
    var rebuilt: [String] = []
    var equalCount = 0
    for step in editSteps {
        switch step {
        case .equal(let lhsIdx, let rhsIdx):
            #expect(lhsSeq[lhsIdx] == rhsSeq[rhsIdx])
            rebuilt.append(lhsSeq[lhsIdx])
            equalCount += 1
        case .insert(let rhsIdx):
            rebuilt.append(rhsSeq[rhsIdx])
        case .delete:
            break
        }
    }
    #expect(rebuilt == rhsSeq)
    #expect(equalCount == 3)
}

@Test("Strict Excel CDR strips hidden/veryHidden sheet, row, and column strings from xl/sharedStrings.xml while keeping rich text")
func strictExcelCDRPurgesHiddenSharedStringsAndPreservesRichText() throws {
    var visible = Worksheet(name: "Visible")
    var richCell = Cell(.text("Approved Summary"))
    richCell.richTextSI = SwiftOfficeCore.XMLElement("si", elements: [
        SwiftOfficeCore.XMLElement("r", elements: [
            SwiftOfficeCore.XMLElement("rPr", elements: [SwiftOfficeCore.XMLElement("b")]),
            SwiftOfficeCore.XMLElement("t", text: "Approved")
        ]),
        SwiftOfficeCore.XMLElement("r", elements: [
            SwiftOfficeCore.XMLElement("t", [("xml:space", "preserve")], text: " Summary")
        ])
    ])
    visible.cells[try CellAddress("A1")] = richCell
    visible.cells[try CellAddress("A2")] = Cell(.text("VisiblePublicMetric"))
    visible.cells[try CellAddress("A3")] = Cell(.text("HiddenRowLeak"))
    visible.cells[try CellAddress("B1")] = Cell(.text("HiddenColumnLeak"))
    visible.hiddenRows = [3]
    visible.hiddenColumns = [2]

    var hiddenSheet = Worksheet(name: "HiddenOps", rows: [["HiddenSheetSecret"]])
    hiddenSheet.visibility = .hidden
    var veryHiddenSheet = Worksheet(name: "Vault", rows: [["VeryHiddenSheetSecret"]])
    veryHiddenSheet.visibility = .veryHidden

    let rawXLSX = try Workbook(sheets: [visible, hiddenSheet, veryHiddenSheet]).data()
    let preZip = try ZIPArchive(data: rawXLSX)
    let preSST = String(decoding: try #require(preZip["xl/sharedStrings.xml"]), as: UTF8.self)
    #expect(preSST.contains("HiddenSheetSecret") && preSST.contains("VeryHiddenSheetSecret"))
    #expect(preSST.contains("HiddenRowLeak") && preSST.contains("HiddenColumnLeak"))

    var doc = try OfficeDocument(data: rawXLSX)
    let report = try doc.sanitize(options: .strict)
    #expect(!report.rebuiltFile)

    let sanitizedBytes = try doc.data()
    let postZip = try ZIPArchive(data: sanitizedBytes)
    let postSST = String(decoding: try #require(postZip["xl/sharedStrings.xml"]), as: UTF8.self)
    #expect(!postSST.contains("HiddenSheetSecret"))
    #expect(!postSST.contains("VeryHiddenSheetSecret"))
    #expect(!postSST.contains("HiddenRowLeak"))
    #expect(!postSST.contains("HiddenColumnLeak"))
    #expect(postSST.contains("VisiblePublicMetric"))
    #expect(postSST.contains("<rPr>") && postSST.contains("<b/>") && postSST.contains("Approved"))

    let reopened = try Workbook(data: sanitizedBytes)
    #expect(reopened.sheets.count == 1)
    #expect(try reopened.sheets[0].cell(at: "A1")?.value == .text("Approved Summary"))
    #expect(try reopened.sheets[0].cell(at: "A2")?.value == .text("VisiblePublicMetric"))
    #expect(reopened.sheets[0].cells[try CellAddress("A1")]?.richTextSI != nil)
}

@Test("OfficeDocument.export(.pdf) uses PDFDrawing with /ToUnicode CMaps across Word, Excel, and PowerPoint")
func officeDocumentExportPDFIncludesToUnicodeCMaps() throws {
    let sampleText = "明石市魚住町 🚀 葛\u{E0100} Verified Confidential"
    let docs: [OfficeDocument] = [
        .word(WordDocument(blocks: [.paragraph(sampleText)])),
        .spreadsheet(Workbook(sheets: [Worksheet(name: "S1", rows: [[Cell(.text(sampleText))]])])),
        .presentation(Presentation(slides: [Slide(title: sampleText)]))
    ]
    for doc in docs {
        let pdfBytes = try doc.export(.pdf)
        let pdfASCII = String(decoding: pdfBytes, as: UTF8.self)
        #expect(pdfASCII.hasPrefix("%PDF-1.4\n"))
        #expect(pdfASCII.contains("/ToUnicode"))
    }
}

@Test("Strict and Maximum Excel CDR wipe pre-rendered PivotTable grids, prune hidden-column fields, and scrub hidden table columns")
func excelCDRWipesAndRefreshesMaterializedPivotGridsAndHiddenPivotColumns() throws {
    var visible = Worksheet(name: "Visible")
    visible.cells[try CellAddress("A1")] = "Category"
    visible.cells[try CellAddress("B1")] = "HiddenColLeak"
    visible.cells[try CellAddress("C1")] = "Amount"
    visible.cells[try CellAddress("A2")] = "VisibleBucket"
    visible.cells[try CellAddress("B2")] = "SecretAxisVal"
    visible.cells[try CellAddress("C2")] = 100
    visible.cells[try CellAddress("A3")] = "HiddenRowLeak"
    visible.cells[try CellAddress("B3")] = "SecretRowAxis"
    visible.cells[try CellAddress("C3")] = 999
    visible.hiddenRows = [3]
    visible.hiddenColumns = [2]
    visible.tables = [
        SpreadsheetTable(
            name: "SalesTbl",
            sheetName: "Visible",
            range: try CellRange("A1:C3"),
            columnNames: ["Category", "HiddenColLeak", "Amount"]
        )
    ]

    var hiddenSrc = Worksheet(
        name: "HiddenSrc",
        rows: [["SecretGroup", "SecretMetric"], ["HiddenSourcePivotLeak", 7777]]
    )
    hiddenSrc.visibility = .hidden

    let visiblePivot = PivotTable(
        name: "RedPivot",
        sourceSheetName: "Visible",
        sourceRange: try CellRange("A1:C3"),
        targetSheetName: "Visible",
        targetOrigin: try CellAddress("F1"),
        rowFields: ["Category"],
        columnFields: ["HiddenColLeak"],
        valueFields: [PivotTable.ValueField(sourceColumn: "Amount", aggregation: .sum)]
    )
    let hiddenSourcePivot = PivotTable(
        name: "HiddenSrcPivot",
        sourceSheetName: "HiddenSrc",
        sourceRange: try CellRange("A1:B2"),
        targetSheetName: "Visible",
        targetOrigin: try CellAddress("K1"),
        rowFields: ["SecretGroup"],
        valueFields: [PivotTable.ValueField(sourceColumn: "SecretMetric", aggregation: .sum)]
    )

    var rawBook = Workbook(
        sheets: [visible, hiddenSrc],
        pivotTables: [visiblePivot, hiddenSourcePivot]
    )
    try rawBook.refreshPivotTables()
    let rawBytes = try rawBook.data()

    let forbidden = [
        "HiddenRowLeak", "HiddenColLeak", "SecretAxisVal", "SecretRowAxis",
        "HiddenSourcePivotLeak", "SecretGroup", "SecretMetric", "999", "1099", "7777"
    ]
    for profile: SanitizeOptions in [.strict, .maximum] {
        var doc = try OfficeDocument(data: rawBytes)
        _ = try doc.sanitize(options: profile)
        let cleanBytes = try doc.data()
        let zip = try ZIPArchive(data: cleanBytes)
        for entry in zip.entries {
            let text = String(decoding: try #require(zip[entry.path]), as: UTF8.self)
            for token in forbidden {
                #expect(!text.contains(token), "Leaked \(token) in \(entry.path)")
            }
        }
        let reopened = try Workbook(data: cleanBytes)
        #expect(reopened.pivotTables.count == 1)
        #expect(reopened.pivotTables[0].columnFields.isEmpty)
        #expect(try reopened.sheets[0].cell(at: "F2")?.value == .text("VisibleBucket"))
        #expect(try reopened.sheets[0].cell(at: "G2")?.value == .number(100))
        #expect(try reopened.sheets[0].cell(at: "K2") == nil)
    }
}
