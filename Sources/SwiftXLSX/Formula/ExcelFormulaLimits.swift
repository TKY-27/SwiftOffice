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
        /// A count that is allowed besides those.
        let exception: Int?
        let references: [Positions]

        func accepts(_ count: Int) -> Bool {
            count == exception || count >= minimum && count <= maximum && (count - minimum).isMultiple(of: step)
        }
    }

    /// `names` are those that `LET` and `LAMBDA` give to values, in capital letters. They come before functions of the same name.
    static func problem(in formula: FormulaAST, insideFunctions depth: Int = 0, names: Set<String> = []) -> String? {
        func firstProblem(_ formulas: [FormulaAST], insideFunctions depth: Int) -> String? {
            for formula in formulas {
                if let problem = problem(in: formula, insideFunctions: depth, names: names) { return problem }
            }
            return nil
        }
        switch formula {
        case .omitted, .string, .boolean, .cell, .columnRange, .rowRange, .structuredReference: return nil
        case .named(let sheet, let name):
            guard sheet == nil, !names.contains(name.uppercased()), isRowOrColumn(name) else { return nil }
            return "Excel reads \(name) as a row or column, not as a name."
        case .number(let value): return problem(with: value)
        case .error(let error):
            return error.savedValue == error.rawValue ? nil : "Excel does not accept \(error.rawValue) in a formula."
        case .arrayLiteral(let rows):
            for case .number(let value) in rows.joined() {
                if let problem = problem(with: abs(value)) { return problem }
            }
            return nil
        case .spillRange(let operand), .implicitIntersection(let operand), .unary(_, let operand), .percent(let operand),
             .finalSum(let operand):
            return problem(in: operand, insideFunctions: depth, names: names)
        case .binary(_, let left, let right): return firstProblem([left, right], insideFunctions: depth)
        case .chain(let first, let links): return firstProblem([first] + links.map(\.rhs), insideFunctions: depth)
        case .invocation(let callee, let arguments): return firstProblem([callee] + arguments, insideFunctions: depth)
        case .functionCall(let name, let arguments):
            guard depth < maximumNestedFunctions else { return "Excel accepts at most \(maximumNestedFunctions) nested functions." }
            let function = ExcelNameNormalizer.normalizeFunctionName(name)
            if names.contains(function) { return firstProblem(arguments, insideFunctions: depth + 1) }
            if let problem = problem(with: function, arguments, names: names) { return problem }
            guard function == "LET" || function == "LAMBDA" else { return firstProblem(arguments, insideFunctions: depth + 1) }
            return problem(naming: arguments, of: function, insideFunctions: depth + 1, names: names)
        }
    }

    /// `LET(name, value, …, result)` and `LAMBDA(name, …, result)`.
    private static func problem(
        naming arguments: [FormulaAST], of function: String, insideFunctions depth: Int, names: Set<String>
    ) -> String? {
        var names = names
        var name: String?
        for (position, argument) in arguments.enumerated() {
            guard position < arguments.count - 1, function == "LAMBDA" || position.isMultiple(of: 2) else {
                if let problem = problem(in: argument, insideFunctions: depth, names: names) { return problem }
                // The value of a name does not know the name yet.
                if let known = name { names.insert(known) }
                name = nil
                continue
            }
            switch argument {
            case .named(nil, let word):
                name = ExcelNameNormalizer.normalizeIdentifier(word).uppercased()
                if function == "LAMBDA", let known = name { names.insert(known) }
            case .structuredReference where function == "LAMBDA": break // `[name]` is a parameter that can be left out.
            default: return "Argument \(position + 1) of \(function) must be a name."
            }
        }
        return nil
    }

    /// `r`, `c`, `rc` and `r1c1`.
    static func isRowOrColumn(_ name: String) -> Bool {
        var rest = Substring(name.lowercased())
        for letter in ["r", "c"] where rest.hasPrefix(letter) { rest = rest.dropFirst().drop { $0.isASCII && $0.isNumber } }
        return rest.isEmpty
    }

    private static func problem(with number: Double) -> String? {
        guard number >= 1e308 || (number > 0 && number < smallestNumber) else { return nil }
        return "The number \(number) is outside the range of Excel."
    }

    private static func problem(with function: String, _ arguments: [FormulaAST], names: Set<String>) -> String? {
        guard let signature = signatures[function] else { return nil }
        guard signature.accepts(arguments.count) else {
            let least = signature.minimum, most = signature.maximum
            let count = least == most ? "\(least)" : most >= 254 ? "at least \(least)" : "\(least) to \(most)"
            return "\(function) takes \(count) arguments\(signature.step == 2 ? " in pairs" : ""), not \(arguments.count)."
        }
        for (position, argument) in arguments.enumerated() where isValue(argument, names: names) {
            if signature.references.contains(where: { $0.contains(position) }) {
                return "Argument \(position + 1) of \(function) must be a reference to cells."
            }
        }
        return nil
    }

    /// Whether the argument can never be a reference.
    private static func isValue(_ argument: FormulaAST, names: Set<String>) -> Bool {
        switch argument {
        case .omitted, .number, .string, .boolean, .arrayLiteral, .unary, .percent: return true
        case .binary(let op, _, _): return !op.joinsReferences
        case .chain(_, let links): return !links.allSatisfy(\.op.joinsReferences)
        case .functionCall(let name, _):
            let function = ExcelNameNormalizer.normalizeFunctionName(name)
            return signatures[function] != nil && !referenceFunctions.contains(function) && !names.contains(function)
        default: return false
        }
    }
}
