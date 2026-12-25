import Foundation
import Testing
@testable import SwiftDOCX
import SwiftOfficeCore

/// Fields hold more than the model shows: locks, form fields, switches, other fields.
@Suite struct WordFieldEditTests {
    private static func part(of document: WordDocument) throws -> String {
        String(decoding: try #require(OPCPackage(data: document.data()).partData("/word/document.xml")), as: UTF8.self)
    }

    private static func character(_ type: String, _ inner: String = "") -> String {
        "<w:r><w:fldChar w:fldCharType=\"\(type)\"\(inner)</w:r>"
    }

    /// Changes the result of the first field and gives the saved part.
    private static func editing(_ field: String) throws -> String {
        var document = try WordDocument(data: WordFixtures.package(document: WordFixtures.wrap("<w:p>\(field)</w:p>")))
        guard case .paragraph(var paragraph) = document.sections[0].blocks[0],
              let index = paragraph.content.firstIndex(where: { if case .field = $0 { true } else { false } }),
              case .field(var edited) = paragraph.content[index] else {
            Issue.record("No field")
            return ""
        }
        edited.cachedResult = "NEW"
        paragraph.content[index] = .field(edited)
        document.sections[0].blocks[0] = .paragraph(paragraph)
        let xml = try part(of: document)
        #expect(xml.contains(">NEW<") && !xml.contains(">OLD<"))
        return xml
    }

    @Test func aNewResultKeepsTheFormFieldAndItsOwnLook() throws {
        let form = "><w:ffData><w:name w:val=\"Text1\"/><w:enabled/><w:calcOnExit w:val=\"0\"/><w:textInput/></w:ffData></w:fldChar>"
        let xml = try Self.editing(
            Self.character("begin", form) + "<w:r><w:instrText xml:space=\"preserve\"> FORMTEXT </w:instrText></w:r>"
                + Self.character("separate", "/>") + "<w:r><w:rPr><w:sz w:val=\"32\"/></w:rPr><w:t>OLD</w:t></w:r>"
                + Self.character("end", "/>")
        )
        #expect(xml.contains("<w:name w:val=\"Text1\"/>") && xml.contains("<w:textInput/>"))
        let result = try #require(xml.range(of: "separate")), text = try #require(xml.range(of: ">NEW<"))
        #expect(xml[result.upperBound..<text.lowerBound].contains("<w:sz w:val=\"32\"/>"))
    }

    @Test func aNewResultKeepsTheInstructionAndTheLock() throws {
        let locked = "<w:r><w:fldChar w:fldCharType=\"begin\" w:fldLock=\"1\"/></w:r>"
            + "<w:r><w:instrText xml:space=\"preserve\"> SAVEDATE \\* MERGEFORMAT </w:instrText></w:r>"
            + Self.character("separate", "/>") + "<w:r><w:t>OLD</w:t></w:r>" + Self.character("end", "/>")
        let xml = try Self.editing(locked)
        #expect(xml.contains("w:fldLock=\"1\"") && xml.contains("> SAVEDATE \\* MERGEFORMAT <"))
        let simple = try Self.editing("<w:fldSimple w:instr=\" DATE \\* MERGEFORMAT \"><w:r><w:t>OLD</w:t></w:r></w:fldSimple>")
        #expect(simple.contains("<w:fldSimple w:instr=\" DATE \\* MERGEFORMAT \"><w:r>"))
        #expect(!simple.contains("fldChar"))
    }

    @Test func aNewResultKeepsFieldsInTheInstruction() throws {
        func instruction(_ text: String) -> String { "<w:r><w:instrText xml:space=\"preserve\">\(text)</w:instrText></w:r>" }
        let page = Self.character("begin", "/>") + instruction(" PAGE ") + Self.character("separate", "/>")
            + "<w:r><w:t>7</w:t></w:r>" + Self.character("end", "/>")
        let xml = try Self.editing(
            Self.character("begin", "/>") + instruction(" IF ") + page + instruction(" = 7 \"OLD\" \"\" ")
                + Self.character("separate", "/>") + "<w:r><w:t>OLD</w:t></w:r>" + Self.character("end", "/>")
        )
        let order = [" IF ", " PAGE ", ">7<", " = 7 "].compactMap { xml.range(of: $0)?.lowerBound }
        #expect(order.count == 4 && order == order.sorted())
        #expect(xml.components(separatedBy: "\"begin\"").count == 3 && xml.components(separatedBy: "\"end\"").count == 3)
    }

    @Test func aFieldInAnotherDocumentKeepsItsInstruction() throws {
        let field = "<w:r><w:rPr><w:rStyle w:val=\"Local\"/></w:rPr><w:fldChar w:fldCharType=\"begin\"/></w:r>"
            + "<w:r><w:instrText> SAVEDATE \\* MERGEFORMAT </w:instrText></w:r>" + Self.character("separate", "/>")
            + "<w:r><w:t>OLD</w:t></w:r>" + Self.character("end", "/>")
        let source = try WordDocument(data: WordFixtures.package(document: WordFixtures.wrap("<w:p>\(field)</w:p>")))
        let xml = try Self.part(of: WordDocument(blocks: source.sections[0].blocks))
        #expect(xml.contains("> SAVEDATE \\* MERGEFORMAT <") && !xml.contains("Local"))
    }

    @Test("Replaced text can reach into the result of a link field", arguments: [true, false])
    func replacingAcrossALinkField(isSimple: Bool) throws {
        let instruction = "HYPERLINK \"https://example.com\"", inner = "<w:r><w:t>hyperlink</w:t></w:r>"
        let link = isSimple
            ? "<w:fldSimple w:instr=\"\(instruction.replacingOccurrences(of: "\"", with: "&quot;"))\">\(inner)</w:fldSimple>"
            : Self.character("begin", "/>") + "<w:r><w:instrText> \(instruction) </w:instrText></w:r>"
                + Self.character("separate", "/>") + inner + Self.character("end", "/>")
        let body = "<w:p><w:r><w:t xml:space=\"preserve\">This is a </w:t></w:r>\(link)<w:r><w:t>.</w:t></w:r></w:p>"
        var document = try WordDocument(data: WordFixtures.package(document: WordFixtures.wrap(body)))
        #expect(document.replaceText("a hyper", with: "THE ") == 1)
        let saved = try WordDocument(data: document.data())
        #expect(saved.plainText() == document.plainText() && saved.plainText().contains("This is THE link."))
        #expect(try Self.part(of: document).contains("HYPERLINK"))
    }
}
