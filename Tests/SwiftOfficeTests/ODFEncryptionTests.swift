import Foundation
import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing

@Suite("Encrypted OpenDocument")
struct ODFEncryptionTests {
    private static let password = "鍵あり🔐"
    private static let sample = Result {
        try OfficeDocument(WordDocument(blocks: [.paragraph("Confidential")])).convertData(to: .odt, password: password)
    }

    @Test func encryptedFiles() throws {
        let pixels: [UInt8] = [45, 67, 89, 255]
        let picture = ImageAsset(data: try PNGCodec.encodeRGBA(width: 1, height: 1, rgba: pixels))
        let run = WordRun("Confidential", format: WordRunFormat(isBold: true))
        let paragraph = WordParagraph(content: [.text(run), .image(WordImage(image: picture, width: 24, height: 24))])
        let word = OfficeDocument(WordDocument(blocks: [.paragraph(paragraph)]))
        var sheet = Worksheet(name: "Data", rows: [["Confidential", 4]])
        sheet["C1"] = Cell(.number(8), formula: "B1*2")
        let book = OfficeDocument(Workbook(sheets: [sheet]))
        let deck = OfficeDocument(Presentation(slides: [Slide(title: "Confidential")]))
        let cases: [(OfficeDocument, OfficeSaveFormat)] = [(word, .odt), (book, .ods), (deck, .odp)]
        for (source, format) in cases {
            let bytes = try source.convertData(to: format, password: Self.password)
            let inspection = try OfficeDocument.inspect(data: bytes)
            #expect(inspection.isEncrypted && !inspection.isEncryptedOOXML)
            #expect(inspection.encryptionMetadata?.spinCount == 100_000)
            #expect(inspection.encryptionMetadata?.keyBits == 256)
            let entries = try ZIPArchive(data: bytes).entries
            #expect(entries.first?.path == "mimetype" && entries.first?.compress == false)
            for entry in entries where entry.path != "mimetype" && !entry.path.hasPrefix("META-INF/") {
                #expect(!entry.compress && entry.uncompressedSize.isMultiple(of: 16))
                #expect(try entry.decodedData().range(of: Data("Confidential".utf8)) == nil)
            }
            let opened = try OfficeDocument(data: bytes, password: Self.password)
            #expect(opened.plainText().contains("Confidential"))
            if case .spreadsheet(let workbook) = opened { #expect(workbook.sheets.first?["C1"]?.formula == "B1*2") }
            if case .word(let document) = opened {
                guard case .paragraph(let paragraph) = document.blocks.first, case .text(let text) = paragraph.content.first else {
                    Issue.record("Missing styled paragraph")
                    return
                }
                #expect(text.format.isBold == true)
                let package = try OPCPackage(data: document.data())
                #expect(package.partPaths.contains { $0.hasPrefix("/word/media/") })
            }
        }
    }

    /// Independent ODF 1.2 vector made with Python zlib, hashlib.pbkdf2_hmac and OpenSSL enc.
    @Test func sha1StartAndChecksumWithSHA256PRF() throws {
        let manifest = """
        <m:manifest xmlns:m="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" m:version="1.2">
          <m:file-entry m:full-path="/" m:media-type="application/vnd.oasis.opendocument.text"/>
          <m:file-entry m:full-path="content.xml" m:media-type="text/xml" m:size="278">
            <m:encryption-data m:checksum-type="SHA1/1K" m:checksum="TOHOnMW1dNY5DNWnyL+OeO6H0LI=">
              <m:algorithm m:algorithm-name="http://www.w3.org/2001/04/xmlenc#aes256-cbc"
                m:initialisation-vector="EBESExQVFhcYGRobHB0eHw=="/>
              <m:key-derivation m:key-derivation-name="PBKDF2" m:key-size="32" m:iteration-count="1000"
                m:prf="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#sha256" m:salt="AAECAwQFBgcICQoLDA0ODw=="/>
              <m:start-key-generation m:start-key-generation-name="SHA1" m:key-size="20"/>
            </m:encryption-data>
          </m:file-entry>
        </m:manifest>
        """
        let text = "0HHPsSsNsS8Gvhj2ftPhtZqY3IMisZdhJOghdnRO7daPstdWBMkoxEQs8e0VHu1C7wctkkSCAcVrUbyDGnZB/26e4GRhJtOd"
            + "89a6TVr6D7Xwp7MI3gjOjhZ6zZu/y+7d4/QNA5fW/Ioy50h15YhFGqWPRtM0nJurHeqhhszdW0JP6pS96xh6yPieRo4eDLfX"
        let entries = [
            ZIPEntry(path: "mimetype", data: Data("application/vnd.oasis.opendocument.text".utf8), compress: false),
            ZIPEntry(path: "META-INF/manifest.xml", data: Data(manifest.utf8)),
            ZIPEntry(path: "content.xml", data: try #require(Data(base64Encoded: text)), compress: false)
        ]
        let data = try ZIPArchive(entries: entries).serialize()
        #expect(try OfficeDocument(data: data, password: "password").plainText().contains("Independent"))
        #expect(throws: OfficeError.wrongPassword) { try OfficeDocument.inspect(data: data, password: "bad") }
        #expect(try OfficeDocument.inspect(data: data, password: "password").isEncrypted)
    }

    @Test func pbkdf2Vectors() throws {
        let vectors: [(OfficeHashAlgorithm, String)] = [
            (.sha1, "4b007901b765489abead49d926f721d065a429c12e463f6c4cd79401085b03db"),
            (.sha256, "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
        ]
        let password = Array("password".utf8), salt = Array("salt".utf8)
        for (prf, hex) in vectors {
            let key = OfficeCryptoPrimitives.purePBKDF2(password, salt: salt, rounds: 4096, prf: prf)
            #expect(key.map { String(format: "%02x", $0) }.joined() == hex)
            #expect(try OfficeCryptoPrimitives.pbkdf2(password, salt: salt, rounds: 4096, prf: prf) == key)
        }
    }

    @Test func limitsRemainCompatible() throws {
        let encoded = try JSONEncoder().encode(SecurityLimits.standard)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("encryptionIterations"))
        let limits = try JSONDecoder().decode(SecurityLimits.self, from: encoded)
        #expect(limits == .standard && limits.maxEncryptionIterations == 10_000_000)
        let custom = SecurityLimits(maxEncryptionIterations: 2_000)
        #expect(try JSONDecoder().decode(SecurityLimits.self, from: JSONEncoder().encode(custom)) == custom)
    }

    @Test func unsupportedAlgorithmsBeforeParameters() throws {
        var archive = try ZIPArchive(data: Self.sample.get())
        let index = try #require(archive.entries.firstIndex { $0.path == "META-INF/manifest.xml" })
        let xml = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
            .replacingOccurrences(of: "manifest:initialisation-vector", with: "manifest:other")
            .replacingOccurrences(of: "manifest:iteration-count", with: "manifest:rounds")
        for (from, to) in [("aes256-cbc", "aes256-gcm"), ("aes256-cbc", "Blowfish"), ("PBKDF2", "Argon2id")] {
            archive.entries[index].payload = .uncompressed(Data(xml.replacingOccurrences(of: from, with: to).utf8))
            let data = try archive.serialize()
            do {
                _ = try OfficeDocument(data: data, password: Self.password)
                Issue.record("Expected unsupportedEncryption for \(to)")
            } catch OfficeError.unsupportedEncryption {
            } catch {
                Issue.record("Unexpected error \(error)")
            }
        }
    }

    @Test func mixedPrimaryParts() throws {
        var archive = try ZIPArchive(data: Self.sample.get())
        let index = try #require(archive.entries.firstIndex { $0.path == "META-INF/manifest.xml" })
        var xml = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
        let entry = try #require(xml.range(of: "manifest:full-path=\"content.xml\""))
        let start = try #require(xml[entry.upperBound...].range(of: "<manifest:encryption-data")?.lowerBound)
        let end = try #require(xml[start...].range(of: "</manifest:encryption-data>")?.upperBound)
        xml.removeSubrange(start..<end)
        archive.entries[index].payload = .uncompressed(Data(xml.utf8))
        let content = try #require(archive.entries.firstIndex { $0.path == "content.xml" })
        archive.entries[content].payload = .uncompressed(Data("<content/>".utf8))
        let data = try archive.serialize()
        do {
            _ = try OfficeDocument(data: data, password: Self.password)
            Issue.record("Expected damaged error for mixed primary parts")
        } catch OfficeError.damaged(_, part: "content.xml") {
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test func passwordAndBudget() throws {
        let data = try Self.sample.get()
        #expect(throws: OfficeError.passwordRequired) { try OfficeDocument(data: data) }
        #expect(throws: OfficeError.wrongPassword) { try OfficeDocument(data: data, password: "incorrect") }
        do {
            _ = try OfficeDocument(data: data, password: Self.password, limits: SecurityLimits(maxEncryptionIterations: 99_999))
            Issue.record("Expected limitExceeded for iteration cap")
        } catch OfficeError.limitExceeded {
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test func invalidCiphertextAndManifest() throws {
        let data = try Self.sample.get()
        for change in ["checksum", "padding", "ciphertext", "size", "algorithm"] {
            var archive = try ZIPArchive(data: data)
            let path = ["padding", "ciphertext"].contains(change) ? "content.xml" : "META-INF/manifest.xml"
            let index = try #require(archive.entries.firstIndex { $0.path == path })
            var bytes = try archive.entries[index].decodedData()
            switch change {
            case "padding": bytes[bytes.count - 17] ^= 0x80
            case "ciphertext": bytes[0] ^= 1
            default:
                var xml = String(decoding: bytes, as: UTF8.self)
                switch change {
                case "checksum":
                    let start = try #require(xml.range(of: "manifest:checksum=\"")?.upperBound)
                    xml.replaceSubrange(start...start, with: xml[start] == "A" ? "B" : "A")
                case "size": xml = xml.replacingOccurrences(of: "manifest:size=\"", with: "manifest:size=\"9")
                default: xml = xml.replacingOccurrences(of: "aes256-cbc", with: "unknown")
                }
                bytes = Data(xml.utf8)
            }
            archive.entries[index].payload = .uncompressed(bytes)
            let tampered = try archive.serialize()
            #expect(throws: OfficeError.self) { try OfficeDocument(data: tampered, password: Self.password) }
        }
    }
}
