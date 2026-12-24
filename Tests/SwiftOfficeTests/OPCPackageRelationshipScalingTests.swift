import Foundation
import Testing
@testable import SwiftOfficeCore

@Suite struct OPCPackageRelationshipScalingTests {
    @Test func twentyThousandExternalLinksGetUniqueIDs() {
        var pkg = OPCPackage()
        let count = 20_000
        for idx in 0..<count {
            _ = pkg.addRelationship(
                from: "/xl/worksheets/sheet1.xml",
                type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink",
                target: "https://example.com/\(idx)",
                isExternal: true
            )
        }
        let rels = pkg.relationships(for: "/xl/worksheets/sheet1.xml")
        #expect(rels.count == count)
        #expect(Set(rels.map(\.id)).count == count)
    }

    @Test func directRelationshipsMutationInvalidatesIDIndex() {
        var pkg = OPCPackage()
        let part = "/xl/worksheets/sheet1.xml"
        let first = pkg.addRelationship(from: part, type: "t", target: "https://a.example", isExternal: true)
        let second = pkg.addRelationship(from: part, type: "t", target: "https://b.example", isExternal: true)
        #expect(first == "rId1" && second == "rId2")
        pkg.relationshipsByPart[part]?.removeAll { $0.id == "rId1" }
        let reused = pkg.addRelationship(from: part, type: "t", target: "https://c.example", isExternal: true)
        #expect(reused == "rId1")
    }
}
