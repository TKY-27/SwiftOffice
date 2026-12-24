/// What Excel accepts in the formulas of a file. A single formula beyond it, and Excel asks to repair the whole workbook.
enum ExcelFormulaLimits {
    static let maximumNestedFunctions = 65
    /// Just below 1E-309, which Excel still accepts. Written out, the number is a compiler warning.
    private static let smallestNumber = 9.9e-301 * 1e-9

    /// How many arguments a function takes, and which of them must be references.
    struct Signature {
        struct Positions {
            let first: Int
            var step: Int?

            init(_ text: Substring) {
                first = Int(text.prefix { $0.isNumber }) ?? 0
                step = text.hasSuffix("+") ? 1 : text.hasSuffix("/") ? 2 : nil
            }

            func contains(_ position: Int) -> Bool {
                guard let step else { return position == first }
                return position >= first && (position - first).isMultiple(of: step)
            }
        }

        let minimum: Int
        let maximum: Int
        let step: Int
        let references: [Positions]

        func accepts(_ count: Int) -> Bool {
            count >= minimum && count <= maximum && (count - minimum).isMultiple(of: step)
        }
    }

    static func problem(in formula: FormulaAST, insideFunctions depth: Int = 0) -> String? {
        func firstProblem(_ formulas: [FormulaAST], insideFunctions depth: Int) -> String? {
            for formula in formulas {
                if let problem = problem(in: formula, insideFunctions: depth) { return problem }
            }
            return nil
        }
        switch formula {
        case .omitted, .string, .boolean, .cell, .columnRange, .rowRange, .named, .structuredReference: return nil
        case .number(let value): return problem(with: value)
        case .error(let error):
            return error.savedValue == error.rawValue ? nil : "Excel does not accept \(error.rawValue) in a formula."
        case .arrayLiteral(let rows):
            for case .number(let value) in rows.joined() {
                if let problem = problem(with: abs(value)) { return problem }
            }
            return nil
        case .spillRange(let operand), .implicitIntersection(let operand), .unary(_, let operand), .percent(let operand):
            return problem(in: operand, insideFunctions: depth)
        case .binary(_, let left, let right): return firstProblem([left, right], insideFunctions: depth)
        case .chain(let first, let links): return firstProblem([first] + links.map(\.rhs), insideFunctions: depth)
        case .invocation(let callee, let arguments): return firstProblem([callee] + arguments, insideFunctions: depth)
        case .functionCall(let name, let arguments):
            guard depth < maximumNestedFunctions else { return "Excel accepts at most \(maximumNestedFunctions) nested functions." }
            return problem(with: ExcelNameNormalizer.normalizeFunctionName(name), arguments)
                ?? firstProblem(arguments, insideFunctions: depth + 1)
        }
    }

    private static func problem(with number: Double) -> String? {
        guard number >= 1e308 || (number > 0 && number < smallestNumber) else { return nil }
        return "The number \(number) is outside the range of Excel."
    }

    private static func problem(with function: String, _ arguments: [FormulaAST]) -> String? {
        guard let signature = signatures[function] else { return nil }
        guard signature.accepts(arguments.count) else {
            let least = signature.minimum, most = signature.maximum
            let count = least == most ? "\(least)" : most >= 254 ? "at least \(least)" : "\(least) to \(most)"
            return "\(function) takes \(count) arguments\(signature.step == 2 ? " in pairs" : ""), not \(arguments.count)."
        }
        for (position, argument) in arguments.enumerated() where isValue(argument) {
            if signature.references.contains(where: { $0.contains(position) }) {
                return "Argument \(position + 1) of \(function) must be a reference to cells."
            }
        }
        return nil
    }

    /// Whether the argument can never be a reference.
    private static func isValue(_ argument: FormulaAST) -> Bool {
        switch argument {
        case .omitted, .number, .string, .boolean, .arrayLiteral, .unary, .percent: return true
        case .binary(let op, _, _): return !op.joinsReferences
        case .chain(_, let links): return !links.allSatisfy(\.op.joinsReferences)
        case .functionCall(let name, _):
            let function = ExcelNameNormalizer.normalizeFunctionName(name)
            return signatures[function] != nil && !referenceFunctions.contains(function)
        default: return false
        }
    }
}
