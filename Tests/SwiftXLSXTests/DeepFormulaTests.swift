#if canImport(Dispatch)
import Dispatch
#endif
import Foundation
import Testing
@testable import SwiftXLSX

private func run(_ text: String, _ count: Int) -> String { String(repeating: text, count: count) }

/// Formulas that would overflow a small stack if the tree were walked one frame per operator.
@Suite("Deep formulas")
struct DeepFormulaTests {
    /// Runs on a thread as small as those that servers use for their work.
    private static func onSmallStack<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T {
        #if os(WASI)
        return body() // There are no threads.
        #else
        nonisolated(unsafe) var result: T?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = body()
            done.signal()
        }
        #if DEBUG
        // Without optimization, one level takes 5 KB on a Mac and more on Windows, where 2 MB are not enough.
        thread.stackSize = 4 * 1024 * 1024
        #else
        thread.stackSize = 512 * 1024
        #endif
        thread.start()
        done.wait()
        return result!
        #endif
    }

    private static func calculated(_ formula: String) -> CellValue? {
        onSmallStack {
            var sheet = Worksheet(name: "Data")
            sheet["A1"] = 1
            sheet["B1"] = Cell(.blank, formula: formula)
            var book = Workbook(sheets: [sheet])
            _ = book.validate()
            _ = try? book.data()
            book.recalculate()
            return book.sheets[0]["B1"]?.value
        }
    }

    @Test("A long run of operators is calculated from left to right")
    func longRuns() {
        #expect(Self.calculated("1" + run("+A1", 2700)) == .number(2701))
        #expect(Self.calculated("10000" + run("-A1*2", 1600)) == .number(6800))
        #expect(Self.calculated("2^3^2-1-1&\"x\"") == .text("62x"))
        #expect(Self.calculated("SUM((A1,A1,A1,A1))") == .number(4))
    }

    @Test("64 nested functions, the limit of Excel, are calculated")
    func nestedFunctions() {
        let formula = [run("IF(A1=1,1+(", 64), "1", run("),0)", 64)].joined()
        #expect(Self.calculated(formula) == .number(65))
    }

    private static let refusedFormulas: [String] = [
        [run("(", 100_000), "1", run(")", 100_000)].joined(),
        [run("-", 100_000), "1"].joined(),
        ["1", run("%", 100_000)].joined(),
        ["A1", run("()", 100_000)].joined(),
        ["{", run("-", 100_000), "1}"].joined(),
        run("SUM(", 100_000)
    ]

    @Test("Deeper nesting is refused instead of overflowing the stack", arguments: refusedFormulas)
    func tooDeep(formula: String) {
        let refused = Self.onSmallStack {
            do {
                _ = try FormulaParser().parse(formula)
                return false
            } catch {
                return error as? FormulaParseError == .nestedTooDeeply
            }
        }
        #expect(refused)
    }

    #if !os(WASI) // Four times the depth that Excel allows needs a thread with more stack.
    private static let deepestFormulas: [String] = [
        [run("(", 255), "1", run(")", 255)].joined(),
        [run("-(1+", 85), "1", run(")", 85)].joined(),
        [run("ABS(", 255), "1", run(")", 255)].joined(),
        [run("IF(1,", 255), "1", run(")", 255)].joined()
    ]

    @Test("The deepest formula that the parser accepts is calculated", arguments: deepestFormulas)
    func deepest(formula: String) {
        #expect(Self.calculated(formula) == .number(formula.hasPrefix("-") ? -2 : 1))
        let direct = Self.onSmallStack { Workbook(sheets: [Worksheet(name: "Data")]).evaluate(formula) }
        #expect(direct == .number(formula.hasPrefix("-") ? -2 : 1))
    }
    #endif

    @Test("A function that calls itself with a deep body does not overflow the stack")
    func recursiveLambda() {
        let body = [run("CONCATENATE(", 200), "g(g,x+1)", run(")", 200)].joined()
        #expect(Self.calculated("LET(f,LAMBDA(g,x,\(body)),f(f,1))") == .error(.num))
    }

    @Test("A long chain of defined names does not overflow the stack")
    func definedNames() {
        let value = Self.onSmallStack { () -> CellValue? in
            var sheet = Worksheet(name: "Data")
            sheet["B1"] = Cell(.blank, formula: "Name_0")
            var book = Workbook(sheets: [sheet])
            for index in 0..<5000 { book.definedNames["Name_\(index)"] = "=1+Name_\(index + 1)" }
            book.recalculate()
            return book.sheets[0]["B1"]?.value
        }
        #expect(value != .number(5000))
    }
}
