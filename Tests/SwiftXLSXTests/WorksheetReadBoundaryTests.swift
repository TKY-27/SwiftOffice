import Foundation
import Testing
@testable import SwiftXLSX

@Suite struct WorksheetReadBoundaryTests {
    @Test func estimateCellCountHintEmptyTinyBoundaryAndHostileInputs() {
        #expect(Worksheet.estimateCellCountHint(Data(), remaining: 1_000_000) == 0)
        #expect(Worksheet.estimateCellCountHint(Data("<c r=\"A1\"/>".utf8), remaining: 1_000_000) == 0)
        // Below 65_536 threshold returns 0.
        let justBelow = Data(repeating: 0x20, count: 65_535)
        #expect(Worksheet.estimateCellCountHint(justBelow, remaining: 10_000_000) == 0)
        // At 65_536 with `<c ` right at the trailing boundary (bytes.count - 3..<bytes.count).
        var atBoundary = Data(repeating: 0x20, count: 65_533)
        atBoundary.append(contentsOf: "<c ".utf8)
        #expect(atBoundary.count == 65_536)
        #expect(Worksheet.estimateCellCountHint(atBoundary, remaining: 10_000_000) == 1)
        // Comment marker `<!` aborts the heuristic safely.
        var withComment = Data("<!-- ".utf8)
        withComment.append(Data(repeating: 0x20, count: 65_536))
        #expect(Worksheet.estimateCellCountHint(withComment, remaining: 10_000_000) == 0)
        // Zero remaining budget clamps hint to 0.
        #expect(Worksheet.estimateCellCountHint(atBoundary, remaining: 0) == 0)
    }
}
