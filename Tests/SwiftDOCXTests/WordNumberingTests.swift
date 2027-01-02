import Foundation
import Testing
@testable import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender

@Suite("Word numbering")
struct WordNumberingTests {
    @Test("Formats follow ECMA-376 Part 1 §17.18.59", arguments: [
        ("lowerLetter", [1: "a", 26: "z", 27: "aa", 28: "bb", 781: "781"]),
        ("upperRoman", [4: "IV", 1_994: "MCMXCIV", 5_000: "MMMMM", 40_000: "40000"]),
        ("arabicAlpha", [1: "أ", 3: "ت", 28: "ي", 29: "أأ"]),
        ("arabicAbjad", [3: "ج", 4: "د", 28: "غ", 30: "بب"]),
        ("hebrew1", [1: "א", 10: "י", 15: "טו", 16: "טז", 17: "יז", 21: "כא", 115: "קטו", 500: "ך", 1_234: "ארלד", 10_000: "10000"]),
        ("hebrew2", [22: "ת", 23: "את", 24: "בת", 45: "אתת"]),
        ("hindiNumbers", [1: "१", 20: "२०"]),
        ("hindiVowels", [1: "क", 37: "ह", 38: "कक"]),
        ("hindiConsonants", [1: "अ", 17: "अं", 18: "अः", 19: "अअ"]),
        ("thaiNumbers", [9: "๙", 10: "๑๐"]),
        ("thaiLetters", [1: "ก", 3: "ค", 41: "ฮ", 42: "กก"]),
        ("japaneseCounting", [10: "十", 21: "二十一", 100: "百", 123: "百二十三", 1_234: "千二百三十四", 12_345: "一万二千三百四十五"]),
        ("japaneseDigitalTenThousand", [9: "九", 10: "一〇", 1_234: "一二三四"]),
        ("ideographDigital", [10: "一〇", 21: "二一"]),
        ("japaneseLegal", [5: "伍", 10: "壱拾", 1_000: "壱阡", 12_345: "壱萬弐阡参百四拾伍"]),
        ("aiueo", [1: "ｱ", 46: "ﾝ", 47: "ｱ"]),
        ("aiueoFullWidth", [5: "オ", 45: "ヲ", 47: "ア"]),
        ("iroha", [1: "ｲ", 48: "ﾝ", 49: "ｲ"]),
        ("irohaFullWidth", [47: "ス", 48: "ン", 49: "イ"]),
        ("decimalEnclosedCircle", [1: "①", 20: "⑳", 21: "21"]),
        ("decimalFullWidth", [10: "１０"]),
        ("chineseCounting", [10: "十", 21: "二十一", 100: "一○○", 101: "一○一"]),
        ("chineseCountingThousand", [
            10: "十", 11: "十一", 100: "一百", 105: "一百零五", 110: "一百一十", 1_005: "一千零五", 1_050: "一千零五十",
            10_005: "一万零五", 100_000: "一十万", 20_000: "二万"
        ]),
        ("chineseLegalSimplified", [10: "壹拾", 101: "壹佰零壹"]),
        ("ideographTraditional", [1: "甲", 10: "癸", 11: "11"]),
        ("ideographZodiacTraditional", [1: "甲子", 11: "甲戌", 61: "甲子"]),
        ("decimal", [0: "0", 7: "7"])
    ] as [(String, [Int: String])])
    func formats(format: String, expected: [Int: String]) {
        for (value, text) in expected {
            #expect(WordNumberingFormatter.formatNumber(value, format: format) == text, "\(format) \(value)")
        }
    }

    @Test func hugeNumbersStayShort() {
        for format in ["lowerLetter", "upperRoman", "hebrew2", "japaneseCounting", "thaiLetters", "arabicAbjad", "aiueo"] {
            #expect(WordNumberingFormatter.formatNumber(.max, format: format).count <= 31, "\(format)")
        }
    }

    private let namespace = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""

    /// Two sections; notes 7, 5 and 6 are referred to in this order.
    private func notes(_ footnotePr: String, sectionFormat: String = "") throws -> [String] {
        let footnotes = [5, 6, 7].map { WordNote(id: $0, text: "NOTE\($0)") }
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph(WordParagraph(
            content: [5, 6, 7].flatMap { [WordInline.footnoteReference($0), .endnoteReference($0)] }
        ))], footnotes: footnotes, endnotes: footnotes).data())
        func reference(_ id: Int) -> String {
            "<w:p><w:r><w:t>TEXT</w:t></w:r><w:r><w:footnoteReference w:id=\"\(id)\"/><w:endnoteReference w:id=\"\(id)\"/></w:r></w:p>"
        }
        let section = "<w:p><w:pPr><w:sectPr><w:pgSz w:w=\"12240\" w:h=\"15840\"/></w:sectPr></w:pPr></w:p>"
        let body = reference(7) + section + reference(5) + reference(6)
            + "<w:sectPr>\(sectionFormat)<w:pgSz w:w=\"12240\" w:h=\"15840\"/></w:sectPr>"
        package.setBinaryPart("/word/document.xml", data: Data("<w:document \(namespace)><w:body>\(body)</w:body></w:document>".utf8))
        package.setBinaryPart("/word/settings.xml", data: Data("<w:settings \(namespace)>\(footnotePr)</w:settings>".utf8))
        let pages = try WordDocument(data: package.serialize()).allPages()
        return pages.flatMap(\.elements).compactMap { element in
            guard case .textBox(let box) = element else { return nil }
            return box.text.plainText.trimmingCharacters(in: .whitespaces)
        }
    }

    @Test func notesAreNumberedByTheirPlaceInTheText() throws {
        #expect(try notes("") == ["TEXT1i", "1 NOTE7", "TEXT2ii", "TEXT3iii", "i NOTE7", "ii NOTE5", "iii NOTE6", "2 NOTE5", "3 NOTE6"])
    }

    @Test func notesFollowTheirSettings() throws {
        let settings = "<w:footnotePr><w:numFmt w:val=\"upperLetter\"/><w:numStart w:val=\"4\"/></w:footnotePr>"
            + "<w:endnotePr><w:numFmt w:val=\"decimal\"/><w:numRestart w:val=\"eachSect\"/></w:endnotePr>"
        let own = "<w:footnotePr><w:numFmt w:val=\"hebrew1\"/></w:footnotePr>"
        let shown = try notes(settings, sectionFormat: own)
        #expect(shown.filter { $0.hasPrefix("TEXT") } == ["TEXTD1", "TEXTה1", "TEXTו2"])
        #expect(shown.filter { $0.contains("NOTE") } == ["D NOTE7", "1 NOTE7", "1 NOTE5", "2 NOTE6", "ה NOTE5", "ו NOTE6"])
    }

    /// The text on every page of a document with this body, whose footnotes have the texts NOTE1, NOTE2 and so on.
    private func pages(_ body: String, settings: String = "", footer: String? = nil) throws -> [[String]] {
        let references: [WordInline] = (1...4).map { WordInline.footnoteReference($0) }
        let source = WordDocument(
            blocks: [.paragraph(WordParagraph(content: references))],
            footer: footer == nil ? nil : [.paragraph(WordParagraph(content: [.field(.page())]))],
            footnotes: (1...4).map { WordNote(id: $0, text: "NOTE\($0)") }
        )
        var package = try OPCPackage(data: source.data())
        let document = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
        let start = try #require(document.range(of: "<w:body>")).upperBound
        let end = try #require(document.range(of: "<w:sectPr", options: .backwards)).lowerBound
        var changed = String(document[..<start]) + body + String(document[end...])
        if let footer { changed = changed.replacingOccurrences(of: "<w:pgSz", with: footer + "<w:pgSz") }
        package.setBinaryPart("/word/document.xml", data: Data(changed.utf8))
        package.setBinaryPart("/word/settings.xml", data: Data("<w:settings \(namespace)>\(settings)</w:settings>".utf8))
        return try WordDocument(data: package.serialize()).allPages().map { page in
            page.elements.compactMap { element in
                guard case .textBox(let box) = element else { return nil }
                return box.text.plainText.trimmingCharacters(in: .whitespaces)
            }
        }
    }

    private func reference(_ id: Int, mark: String? = nil) -> String {
        "<w:r><w:t>TEXT</w:t></w:r><w:r><w:footnoteReference \(mark == nil ? "" : "w:customMarkFollows=\"1\" ")w:id=\"\(id)\"/>"
            + (mark.map { "<w:t>\($0)</w:t>" } ?? "") + "</w:r>"
    }

    @Test func footnotesStartAgainOnEveryPage() throws {
        let body = "<w:p>\(reference(1))</w:p><w:p>\(reference(2))</w:p><w:p><w:r><w:br w:type=\"page\"/></w:r>\(reference(3))</w:p>"
        let restart = "<w:footnotePr><w:numRestart w:val=\"eachPage\"/></w:footnotePr>"
        #expect(try pages(body, settings: restart) == [["TEXT1", "TEXT2", "1 NOTE1", "2 NOTE2"], ["TEXT1", "1 NOTE3"]])
        #expect(try pages(body) == [["TEXT1", "TEXT2", "1 NOTE1", "2 NOTE2"], ["TEXT3", "3 NOTE3"]])
    }

    @Test func aReferenceWithItsOwnMarkHasNoNumber() throws {
        let body = "<w:p>\(reference(1))</w:p><w:p>\(reference(2, mark: "*"))</w:p><w:p>\(reference(3))</w:p>"
        #expect(try pages(body) == [["TEXT1", "TEXT*", "TEXT2", "1 NOTE1", "NOTE2", "2 NOTE3"]])
    }

    @Test func savingKeepsTheOwnMarkOfAReference() throws {
        var paragraph = WordParagraph(content: [])
        var reference = WordReference(1)
        reference.hasOwnMark.value = true
        paragraph.content = [.footnoteReference(reference), .text(WordRun("*"))]
        let document = WordDocument(blocks: [.paragraph(paragraph)], footnotes: [WordNote(id: 1, text: "Note")])
        let package = try OPCPackage(data: document.data())
        #expect(String(decoding: package.partData("/word/document.xml") ?? Data(), as: UTF8.self).contains("w:customMarkFollows=\"1\""))
    }

    @Test func pageNumbersHaveTheFormatOfTheSection() throws {
        let body = "<w:p><w:r><w:t>One</w:t></w:r></w:p><w:p><w:r><w:br w:type=\"page\"/><w:t>Two</w:t></w:r></w:p>"
        #expect(try pages(body, footer: "") == [["One", "1"], ["Two", "2"]])
        let roman = try pages(body, footer: "<w:pgNumType w:fmt=\"lowerRoman\" w:start=\"3\"/>")
        #expect(roman == [["One", "iii"], ["Two", "iv"]])
    }
}
