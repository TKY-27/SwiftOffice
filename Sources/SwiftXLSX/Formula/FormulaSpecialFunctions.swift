import Foundation

// MARK: - Database (`DSUM` .. `DVARP`), `CELL`/`INFO` Metadata and `CONVERT` Unit Tables

extension FormulaEvaluationEngine {
    private static let databaseFunctions: Set<String> = [
        "DSUM", "DCOUNT", "DCOUNTA", "DAVERAGE", "DMAX", "DMIN",
        "DGET", "DPRODUCT", "DSTDEV", "DSTDEVP", "DVAR", "DVARP"
    ]

    mutating func evaluateExtendedExcel365Function(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        guard Self.databaseFunctions.contains(name) else { return nil }
        return try evaluateDatabaseFunction(name: name, arguments: arguments, context: context)
    }

    private mutating func evaluateDatabaseFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3)
        let database = evaluateAST(arguments[0], context: context)
        if case .scalar(.error(let error)) = database { throw error }
        let dbMat = valueToMatrix(database)
        let critMat = valueToMatrix(evaluateAST(arguments[2], context: context))
        guard !dbMat.isEmpty, !dbMat[0].isEmpty, critMat.count >= 2, !critMat[0].isEmpty else {
            throw .value
        }

        let dbHeaders = dbMat[0]
        let allowsOmittedField = (name == "DCOUNT" || name == "DCOUNTA")
        let targetCol = try resolveDatabaseFieldColumn(
            arguments: arguments,
            headers: dbHeaders,
            allowOmitted: allowsOmittedField,
            context: context
        )
        let critColMap = try buildCriteriaColumnMap(criteriaHeaders: critMat[0], dbHeaders: dbHeaders)
        let matchedRows = filterDatabaseRecords(dbMat: dbMat, critMat: critMat, critColMap: critColMap)

        guard let colIdx = targetCol else {
            return .scalar(.number(Double(matchedRows.count)))
        }
        if name == "DGET" {
            var match: ScalarValue?
            for row in matchedRows where row[colIdx] != .blank && row[colIdx] != .text("") {
                guard match == nil else { throw .num }
                match = row[colIdx]
            }
            guard let match else { throw .value }
            return .scalar(match)
        }

        let fieldCells = matchedRows.map { $0[colIdx] }
        let etaName = Self.databaseAggregateEtaName(for: name)
        return .scalar(evaluateBuiltInEta(fnName: etaName, subset: fieldCells, allValues: []))
    }

    private func buildCriteriaColumnMap(
        criteriaHeaders: [ScalarValue],
        dbHeaders: [ScalarValue]
    ) throws(ExcelError) -> [Int?] {
        var critColMap: [Int?] = []
        critColMap.reserveCapacity(criteriaHeaders.count)
        for critHead in criteriaHeaders {
            if case .error = critHead { throw .value }
            if critHead == .blank {
                critColMap.append(nil)
            } else {
                switch coerceToString(critHead) {
                case .success(let headStr):
                    critColMap.append(findHeaderColumnIndex(name: headStr, headers: dbHeaders))
                case .failure(let err):
                    throw err
                }
            }
        }
        return critColMap
    }

    private func filterDatabaseRecords(
        dbMat: [[ScalarValue]],
        critMat: [[ScalarValue]],
        critColMap: [Int?]
    ) -> [[ScalarValue]] {
        guard dbMat.count >= 2 else { return [] }
        var matchedRows: [[ScalarValue]] = []
        let uses1904 = workbook.uses1904DateSystem
        for rIdx in 1..<dbMat.count {
            let record = dbMat[rIdx]
            if recordMatchesCriteriaTable(
                record: record,
                critMat: critMat,
                colMap: critColMap,
                uses1904: uses1904
            ) {
                matchedRows.append(record)
            }
        }
        return matchedRows
    }

    private static func databaseAggregateEtaName(for name: String) -> String {
        switch name {
        case "DSUM": return "SUM"
        case "DCOUNT": return "COUNT"
        case "DCOUNTA": return "COUNTA"
        case "DAVERAGE": return "AVERAGE"
        case "DMAX": return "MAX"
        case "DMIN": return "MIN"
        case "DPRODUCT": return "PRODUCT"
        case "DSTDEV": return "STDEV.S"
        case "DSTDEVP": return "STDEV.P"
        case "DVAR": return "VAR.S"
        default: return "VAR.P"
        }
    }

    private mutating func resolveDatabaseFieldColumn(
        arguments: [FormulaAST],
        headers: [ScalarValue],
        allowOmitted: Bool,
        context: EvaluationContext
    ) throws(ExcelError) -> Int? {
        if arguments.count <= 1 || arguments[1] == .omitted {
            if allowOmitted { return nil }
            throw .value
        }
        switch argScalar(arguments, 1, context: context) {
        case .error(let err): throw err
        case .blank:
            if allowOmitted { return nil }
            throw .value
        case .number(let num):
            if num == 0 && allowOmitted { return nil }
            guard num >= 1, num < Double(headers.count + 1) else { throw .value }
            let colIdx = Int(Foundation.trunc(num))
            return colIdx - 1
        case .text(let label):
            if label.isEmpty && allowOmitted { return nil }
            if let found = findHeaderColumnIndex(name: label, headers: headers) { return found }
            throw .value
        default:
            throw .value
        }
    }

    private func findHeaderColumnIndex(name: String, headers: [ScalarValue]) -> Int? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        for (idx, cell) in headers.enumerated() {
            if case .success(let hStr) = coerceToString(cell) {
                let exact = hStr.caseInsensitiveCompare(name) == .orderedSame
                let trimmedMatch = hStr.trimmingCharacters(in: .whitespaces)
                    .caseInsensitiveCompare(trimmed) == .orderedSame
                if exact || trimmedMatch {
                    return idx
                }
            }
        }
        return nil
    }

    private func recordMatchesCriteriaTable(
        record: [ScalarValue],
        critMat: [[ScalarValue]],
        colMap: [Int?],
        uses1904: Bool
    ) -> Bool {
        for rIdx in 1..<critMat.count where recordMatchesCriteriaRow(
            record: record, critRow: critMat[rIdx], colMap: colMap, uses1904: uses1904
        ) {
            return true
        }
        return false
    }

    private func recordMatchesCriteriaRow(
        record: [ScalarValue],
        critRow: [ScalarValue],
        colMap: [Int?],
        uses1904: Bool
    ) -> Bool {
        for cIdx in 0..<min(critRow.count, colMap.count) {
            let critVal = critRow[cIdx]
            if critVal == .blank { continue }
            if let dbCol = colMap[cIdx], dbCol < record.count {
                // A formula returning "" is an empty text prefix, distinct from an unused criterion.
                if critVal == .text("") {
                    guard case .text = record[dbCol] else { return false }
                    continue
                }
                // A bare database text criterion is a prefix. An explicit "=" requests an exact match.
                if case .text(let prefix) = critVal, case .text(let text) = record[dbCol],
                   let first = prefix.first, !"=<>".contains(first), !prefix.contains("~"),
                   !CriteriaMatcher.containsUnescapedWildcard(prefix), text.lowercased().hasPrefix(prefix.lowercased()) {
                    continue
                }
                let matcher = CriteriaMatcher(criteria: critVal, uses1904DateSystem: uses1904)
                if !matcher.matches(record[dbCol]) { return false }
            } else {
                switch critVal {
                case .boolean(let flag):
                    if !flag { return false }
                case .number(let num):
                    if num == 0.0 { return false }
                default:
                    return false
                }
            }
        }
        return true
    }

    // MARK: - `CELL` and `INFO` Metadata Helpers

    mutating func evalCellOrInfoMetadata(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        if name == "INFO" {
            return try evalInfoMetadata(arguments: arguments, context: context)
        }
        return try evalCellMetadata(arguments: arguments, context: context)
    }

    private mutating func evalInfoMetadata(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let sheetCount = workbook.sheets.count, missing = missingInput
        return try liftUnaryString(arguments, context: context) { kind throws(ExcelError) in
            let kind = kind.trimmingCharacters(in: .whitespaces).lowercased()
            if kind == "numfile" { return .number(Double(sheetCount)) }
            // The rest describes the computer that calculated the file. These values are only for cells without a result.
            missing.wasNeeded = [
                "directory", "memavail", "memused", "origin", "osversion", "recalc", "release", "system", "totmem"
            ].contains(kind) || missing.wasNeeded
            switch kind {
            case "memavail", "memused", "totmem": throw .na
            case "recalc": return .text("Automatic")
            case "release": return .text("16.0")
            case "system": return .text("mac")
            case "osversion": return .text("macOS")
            case "directory": return .text("/")
            case "origin": return .text("$A$1")
            default: throw .value
            }
        }
    }

    private mutating func evalCellMetadata(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...2)
        let infoType = try argString(arguments, 0, context: context)
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        let (sheetIdx, addr) = try resolveCellMetadataTarget(arguments: arguments, context: context)
        // Without a second argument, this is the cell of the formula. Reading its value would close a circle.
        let scalar = ["contents", "type", "prefix"].contains(infoType) ? readSingleCell(sheetIndex: sheetIdx, address: addr) : .blank
        return .scalar(try resolveCellInfoScalar(
            infoType: infoType,
            scalar: scalar,
            sheetIdx: sheetIdx,
            addr: addr,
            context: context
        ))
    }

    private mutating func resolveCellMetadataTarget(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> (Int, CellAddress) {
        if arguments.count == 2 && arguments[1] != .omitted {
            let val = evaluateAST(arguments[1], context: context)
            if case .scalar(.error(let err)) = val { throw err }
            guard case .reference(let ref) = val, let first = ref.areas.first else { throw .value }
            return (first.startSheetIndex, first.rawRange.normalized.start)
        }
        let fallbackAddr = context.currentAddress ?? CellAddress(uncheckedRow: 1, column: 1)
        return (context.sheetIndex, fallbackAddr)
    }

    private func resolveCellInfoScalar(
        infoType: String,
        scalar: ScalarValue,
        sheetIdx: Int,
        addr: CellAddress,
        context: EvaluationContext
    ) throws(ExcelError) -> ScalarValue {
        switch infoType {
        case "row":
            return .number(Double(addr.row))
        case "col":
            return .number(Double(addr.column))
        case "address":
            let prefix = sheetIdx == context.sheetIndex
                ? ""
                : "\(Self.formatSheetPrefix(workbook.sheets[sheetIdx].name))!"
            return .text("\(prefix)$\(CellAddress.columnName(for: addr.column))$\(addr.row)")
        case "contents":
            return scalar == .blank ? .number(0.0) : scalar
        case "type":
            if scalar == .blank { return .text("b") }
            if case .text = scalar { return .text("l") }
            return .text("v")
        case "width":
            let colW = workbook.sheets[sheetIdx].columnWidths[addr.column] ?? 8.43
            return .number(floor(colW))
        case "filename", "format", "prefix", "protect", "color", "parentheses":
            // These need the place of the file or the look of the cell. The values are only for cells without a saved result.
            missingInput.wasNeeded = true
        default: throw .value
        }
        switch infoType {
        case "filename":
            return .text("")
        case "format":
            return .text("G")
        case "prefix":
            if case .text = scalar { return .text("'") }
            return .text("")
        case "protect":
            return .number(1.0)
        default:
            return .number(0.0)
        }
    }

    static func formatSheetPrefix(_ sheetName: String) -> String {
        let hasSpecial = sheetName.contains { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "." }
        let needsQuotes = sheetName.isEmpty ||
            hasSpecial ||
            (sheetName.first?.isNumber == true) ||
            ((try? CellAddress(sheetName)) != nil)
        if needsQuotes {
            return "'" + sheetName.replacingOccurrences(of: "'", with: "''") + "'"
        }
        return sheetName
    }

    // MARK: - `CONVERT` Physical and Engineering Unit Tables

    private enum UnitCategory: Equatable {
        case mass, distance, time, pressure, force, energy, power
        case magnetism, temperature, volume, area, information, speed
    }

    private struct UnitDef {
        let category: UnitCategory
        let toBase: Double
        let si: Bool
        let bin: Bool

        init(_ category: UnitCategory, _ toBase: Double, si: Bool = false, bin: Bool = false) {
            self.category = category
            self.toBase = toBase
            self.si = si
            self.bin = bin
        }
    }

    private static let siPrefixes: [(String, Double)] = [
        ("da", 1e1), ("e", 1e1), ("Y", 1e24), ("Z", 1e21), ("E", 1e18), ("P", 1e15), ("T", 1e12), ("G", 1e9),
        ("M", 1e6), ("k", 1e3), ("h", 1e2), ("d", 1e-1), ("c", 1e-2), ("m", 1e-3), ("u", 1e-6),
        ("µ", 1e-6), ("n", 1e-9), ("p", 1e-12), ("f", 1e-15), ("a", 1e-18), ("z", 1e-21), ("y", 1e-24)
    ]

    private static let binaryPrefixes: [(String, Double)] = [
        ("Yi", pow(2.0, 80)), ("Zi", pow(2.0, 70)), ("Ei", pow(2.0, 60)), ("Pi", pow(2.0, 50)),
        ("Ti", pow(2.0, 40)), ("Gi", pow(2.0, 30)), ("Mi", pow(2.0, 20)), ("ki", pow(2.0, 10))
    ]

    private static let baseUnits: [String: UnitDef] = [
        "g": .init(.mass, 1.0, si: true),
        "sg": .init(.mass, 14_593.90293720636),
        "lbm": .init(.mass, 453.59237),
        "u": .init(.mass, 1.660538921e-24, si: true),
        "ozm": .init(.mass, 28.349523125),
        "grain": .init(.mass, 0.06479891),
        "cwt": .init(.mass, 45_359.237),
        "shweight": .init(.mass, 45_359.237),
        "uk_cwt": .init(.mass, 50_802.34544),
        "lcwt": .init(.mass, 50_802.34544),
        "stone": .init(.mass, 6_350.29318),
        "ton": .init(.mass, 907_184.74),
        "uk_ton": .init(.mass, 1_016_046.9088),
        "LTON": .init(.mass, 1_016_046.9088),
        "m": .init(.distance, 1.0, si: true),
        "mi": .init(.distance, 1_609.344),
        "Nmi": .init(.distance, 1_852.0),
        "in": .init(.distance, 0.0254),
        "ft": .init(.distance, 0.3048),
        "yd": .init(.distance, 0.9144),
        "ang": .init(.distance, 1e-10, si: true),
        "ell": .init(.distance, 1.143),
        "ly": .init(.distance, 9.4607304725808e15),
        "parsec": .init(.distance, 3.08567758149137e16, si: true),
        "pc": .init(.distance, 3.08567758149137e16, si: true),
        "Pica": .init(.distance, 0.0254 / 72.0),
        "Picapt": .init(.distance, 0.0254 / 72.0),
        "pica": .init(.distance, 0.0254 / 6.0),
        "survey_mi": .init(.distance, 1609.3472186944373),
        "yr": .init(.time, 31_557_600.0),
        "day": .init(.time, 86_400.0),
        "d": .init(.time, 86_400.0),
        "hr": .init(.time, 3_600.0),
        "mn": .init(.time, 60.0),
        "min": .init(.time, 60.0),
        "sec": .init(.time, 1.0, si: true),
        "s": .init(.time, 1.0, si: true),
        "Pa": .init(.pressure, 1.0, si: true),
        "p": .init(.pressure, 1.0, si: true),
        "atm": .init(.pressure, 101_325.0, si: true),
        "at": .init(.pressure, 101_325.0, si: true),
        "mmHg": .init(.pressure, 133.322),
        "Torr": .init(.pressure, 101_325.0 / 760.0),
        "psi": .init(.pressure, 6_894.757293168361),
        "N": .init(.force, 1.0, si: true),
        "dyn": .init(.force, 1e-5, si: true),
        "dy": .init(.force, 1e-5, si: true),
        "pond": .init(.force, 0.00980665, si: true),
        "lbf": .init(.force, 4.4482216152605),
        "J": .init(.energy, 1.0, si: true),
        "e": .init(.energy, 1e-7, si: true),
        "c": .init(.energy, 4.184, si: true),
        "cal": .init(.energy, 4.1868, si: true),
        "eV": .init(.energy, 1.602176565e-19, si: true),
        "ev": .init(.energy, 1.602176565e-19, si: true),
        "HPh": .init(.energy, 2_684_519.5376961728),
        "hh": .init(.energy, 2_684_519.5376961728),
        "Wh": .init(.energy, 3_600.0, si: true),
        "wh": .init(.energy, 3_600.0, si: true),
        "flb": .init(.energy, 1.3558179483314004),
        "BTU": .init(.energy, 1_055.05585262, si: true),
        "btu": .init(.energy, 1_055.05585262, si: true),
        "W": .init(.power, 1.0, si: true),
        "w": .init(.power, 1.0, si: true),
        "HP": .init(.power, 745.69987158227022),
        "h": .init(.power, 745.69987158227022),
        "PS": .init(.power, 735.49875),
        "T": .init(.magnetism, 1.0, si: true),
        "ga": .init(.magnetism, 1e-4, si: true),
        "l": .init(.volume, 1.0, si: true),
        "L": .init(.volume, 1.0, si: true),
        "lt": .init(.volume, 1.0, si: true),
        "tsp": .init(.volume, 0.0295735295625 / 6.0),
        "tspm": .init(.volume, 0.005),
        "tbs": .init(.volume, 0.0295735295625 / 2.0),
        "oz": .init(.volume, 0.0295735295625),
        "cup": .init(.volume, 0.2365882365),
        "pt": .init(.volume, 0.473176473),
        "us_pt": .init(.volume, 0.473176473),
        "uk_pt": .init(.volume, 0.56826125),
        "qt": .init(.volume, 0.946352946),
        "uk_qt": .init(.volume, 1.1365225),
        "gal": .init(.volume, 3.785411784),
        "uk_gal": .init(.volume, 4.54609),
        "m3": .init(.volume, 1_000.0),
        "in3": .init(.volume, 0.016387064),
        "ft3": .init(.volume, 28.316846592),
        "yd3": .init(.volume, 764.554857984),
        "mi3": .init(.volume, 4.16818182544058e12),
        "GRT": .init(.volume, 2_831.6846592),
        "regton": .init(.volume, 2_831.6846592),
        "MTON": .init(.volume, 1_132.67386368),
        "barrel": .init(.volume, 158.987294928),
        "bushel": .init(.volume, 35.23907016688),
        "m2": .init(.area, 1.0),
        "ha": .init(.area, 10_000.0),
        "ar": .init(.area, 100.0, si: true),
        "us_acre": .init(.area, 4_046.872609874251),
        "uk_acre": .init(.area, 4_046.8564224),
        "ft2": .init(.area, 0.09290304),
        "in2": .init(.area, 0.00064516),
        "yd2": .init(.area, 0.83612736),
        "mi2": .init(.area, 2_589_988.110336),
        "Nmi2": .init(.area, 3_429_904.0),
        "Morgen": .init(.area, 2_500.0),
        "bit": .init(.information, 1.0, si: true, bin: true),
        "byte": .init(.information, 8.0, si: true, bin: true),
        "m/s": .init(.speed, 1.0),
        "m/sec": .init(.speed, 1.0),
        "m/h": .init(.speed, 1.0 / 3_600.0),
        "m/hr": .init(.speed, 1.0 / 3_600.0),
        "mph": .init(.speed, 1_609.344 / 3_600.0),
        "kn": .init(.speed, 1_852.0 / 3_600.0),
        "admkn": .init(.speed, 1_853.184 / 3_600.0)
    ]

    private static func resolveUnit(_ raw: String) -> (category: UnitCategory, scale: Double, tempKind: String?)? {
        let code = raw.hasSuffix("^2") || raw.hasSuffix("^3") ? String(raw.dropLast(2) + raw.suffix(1)) : raw
        switch code {
        case "C", "cel": return (.temperature, 1.0, "C")
        case "F", "fah": return (.temperature, 1.0, "F")
        case "K", "kel": return (.temperature, 1.0, "K")
        case "Rank", "Reau": return (.temperature, 1.0, code)
        default: break
        }
        if let exact = baseUnits[code] { return (exact.category, exact.toBase, nil) }
        if code.hasSuffix("2") || code.hasSuffix("3") {
            let base = String(code.dropLast())
            if ["ang", "ly", "Nmi", "Pica", "Picapt"].contains(base), let length = baseUnits[base]?.toBase {
                let square = length * length
                return code.hasSuffix("2") ? (.area, square, nil) : (.volume, square * length * 1_000, nil)
            }
        }
        for (pfx, mult) in binaryPrefixes where code.hasPrefix(pfx) {
            if let unit = baseUnits[String(code.dropFirst(pfx.count))], unit.bin {
                return (unit.category, unit.toBase * mult, nil)
            }
        }
        for (pfx, mult) in siPrefixes where code.hasPrefix(pfx) {
            let base = String(code.dropFirst(pfx.count))
            guard let unit = baseUnits[base] else { continue }
            if base == "m2" { return (.area, unit.toBase * mult * mult, nil) }
            if base == "m3" { return (.volume, unit.toBase * mult * mult * mult, nil) }
            if unit.si { return (unit.category, unit.toBase * mult, nil) }
        }
        return nil
    }

    static func convertEngineeringUnit(_ value: Double, from: String, to: String) throws(ExcelError) -> Double {
        guard let uFrom = resolveUnit(from),
              let uTo = resolveUnit(to),
              uFrom.category == uTo.category else {
            throw .na
        }
        if uFrom.category == .temperature, let tf = uFrom.tempKind, let tt = uTo.tempKind {
            return try convertTemperature(value, from: tf, to: tt)
        }
        let res = value * (uFrom.scale / uTo.scale)
        guard res.isFinite else { throw .num }
        return res
    }

    private static func convertTemperature(_ value: Double, from tf: String, to tt: String) throws(ExcelError) -> Double {
        let kelvin: Double = switch tf {
        case "C": value + 273.15
        case "F": (value - 32.0) * 5.0 / 9.0 + 273.15
        case "K": value
        case "Rank": value * 5.0 / 9.0
        default: value * 1.25 + 273.15
        }
        guard kelvin >= -1e-9 else { throw .num }
        let out: Double = switch tt {
        case "C": kelvin - 273.15
        case "F": (kelvin - 273.15) * 9.0 / 5.0 + 32.0
        case "K": kelvin
        case "Rank": kelvin * 9.0 / 5.0
        default: (kelvin - 273.15) * 0.8
        }
        guard out.isFinite else { throw .num }
        return out
    }
}
