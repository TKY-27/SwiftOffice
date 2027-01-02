import Foundation
import Testing
@testable import SwiftXLSX

/// Iterative calculation, which is meant for circular formulas only.
struct IterationTests {
    private func calculated(_ formulas: [String: String], values: [String: Double] = [:], iterations: Int = 100) throws -> Worksheet {
        var sheet = Worksheet(name: "S")
        for (address, value) in values { sheet[try CellAddress(address)] = Cell(.number(value)) }
        for (address, formula) in formulas { sheet[try CellAddress(address)] = Cell(formula: formula) }
        var book = Workbook(sheets: [sheet])
        book.recalculate(options: FormulaEvaluationOptions(iterativeCalculation: .init(maxIterations: iterations, maxChange: 0.001)))
        return book.sheets[0]
    }

    @Test func formulasWithoutACycleDoNotDependOnTheLimit() throws {
        var chain: [String: String] = [:]
        for row in 1...150 { chain["A\(row)"] = "A\(row + 1)+1" }
        let sheet = try calculated(chain, values: ["A151": 7], iterations: 1)
        #expect(sheet[1, 1]?.value == .number(157))
        #expect(sheet[150, 1]?.value == .number(8))
    }

    @Test func aCycleGetsItsInputFirstAndItsDependentsLast() throws {
        // The input of the counter and the formulas that use it stand in the wrong order for a pass from top to bottom.
        let formulas = [
            "A1": "A2+1", "A2": "A3*2", "A3": "B1", "B1": "B1+C1", "C1": "C2", "C2": "C3+1"
        ]
        let sheet = try calculated(formulas, values: ["C3": 4], iterations: 3)
        #expect(sheet["B1"]?.value == .number(15))
        #expect(sheet["A3"]?.value == .number(15))
        #expect(sheet["A2"]?.value == .number(30))
        #expect(sheet["A1"]?.value == .number(31))
    }

    @Test func aCycleOfSeveralCellsConverges() throws {
        let sheet = try calculated(["A1": "(B1+2)/2", "B1": "(C1+8)/2", "C1": "A1", "D1": "SUM(A1:C1)"])
        let expected = ["A1": 4.0, "B1": 6.0, "C1": 4.0, "D1": 14.0]
        for (address, value) in expected {
            guard case .number(let result) = sheet[try CellAddress(address)]?.value else {
                Issue.record("No number in \(address)")
                continue
            }
            #expect(abs(result - value) < 0.01)
        }
    }

    @Test func aCycleThatOnlyStartsLaterIsRepeatedToo() throws {
        // A1 refers to itself through B1 from the second step on.
        let sheet = try calculated(["A1": "IF(C1>1,B1+1,0)", "B1": "A1", "C1": "C1+1"], iterations: 5)
        #expect(sheet["C1"]?.value == .number(5))
        guard case .number(let steps) = sheet["A1"]?.value else {
            Issue.record("No number")
            return
        }
        #expect(steps >= 3)
    }

    @Test func settingsAreKeptInJSONAndNewFiles() throws {
        var book = Workbook(sheets: [Worksheet(name: "S")])
        book.sheets[0]["A1"] = Cell(formula: "(B1+2)/2")
        book.sheets[0]["B1"] = Cell(formula: "(A1+8)/2")
        book.iteration = IterativeCalculationOptions(maxIterations: 40, maxChange: 0.0001)
        let json = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))
        #expect(json.iteration == book.iteration)
        var opened = try Workbook(data: json.data())
        #expect(opened.iteration == book.iteration)
        opened.recalculate()
        guard case .number(let result) = opened.sheets[0]["A1"]?.value else {
            Issue.record("No number")
            return
        }
        #expect(abs(result - 4) < 0.001)
    }
}
