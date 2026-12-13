import Foundation

// MARK: - Evaluation Options, Tables, and Iterative Calculation

public struct IterativeCalculationOptions: Equatable, Sendable {
    public var maxIterations: Int
    public var maxChange: Double

    public init(maxIterations: Int = 100, maxChange: Double = 0.001) {
        self.maxIterations = max(1, maxIterations)
        self.maxChange = max(0.0, maxChange)
    }
}

public struct SpreadsheetTable: Equatable, Hashable, Codable, Sendable {
    public var name: String
    public var sheetName: String
    public var range: CellRange
    public var columnNames: [String]
    public var hasHeaderRow: Bool
    public var hasTotalsRow: Bool

    public init(
        name: String,
        sheetName: String,
        range: CellRange,
        columnNames: [String],
        hasHeaderRow: Bool = true,
        hasTotalsRow: Bool = false
    ) {
        self.name = name
        self.sheetName = sheetName
        self.range = range.normalized
        self.columnNames = columnNames
        self.hasHeaderRow = hasHeaderRow
        self.hasTotalsRow = hasTotalsRow
    }
}

public struct FormulaEvaluationOptions: Sendable {
    public typealias TextFormatterHook = @Sendable (
        _ value: ScalarValue,
        _ formatCode: String,
        _ uses1904DateSystem: Bool
    ) -> String?

    public var definedNames: [String: String]
    public var sheetDefinedNames: [String: [String: String]]
    public var tables: [SpreadsheetTable]
    public var iterativeCalculation: IterativeCalculationOptions?
    public var textFormatter: TextFormatterHook?
    public var nowProvider: @Sendable () -> Date

    public init(
        definedNames: [String: String] = [:],
        sheetDefinedNames: [String: [String: String]] = [:],
        tables: [SpreadsheetTable] = [],
        iterativeCalculation: IterativeCalculationOptions? = nil,
        textFormatter: TextFormatterHook? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.definedNames = definedNames
        self.sheetDefinedNames = sheetDefinedNames
        self.tables = tables
        self.iterativeCalculation = iterativeCalculation
        self.textFormatter = textFormatter ?? { scalar, formatCode, use1904 in
            let sv: SpreadsheetValue
            switch scalar {
            case .blank: sv = .number(0)
            case .number(let n): sv = .number(n)
            case .text(let s): sv = .text(s)
            case .boolean(let b): sv = .boolean(b)
            case .date(let d): sv = .number(SpreadsheetFormat.serial(d, epoch1904: use1904))
            case .error(let e): sv = .error(e.rawValue)
            }
            return SpreadsheetFormat.formatValue(sv, formatCode: formatCode, epoch1904: use1904).text
        }
        self.nowProvider = nowProvider
    }
}

// MARK: - Runtime Evaluation Values & References

public enum ScalarValue: Equatable, Sendable {
    case blank
    case number(Double)
    case text(String)
    case boolean(Bool)
    case date(Date)
    case error(ExcelError)

    public init(_ cellValue: CellValue) {
        switch cellValue {
        case .blank:
            self = .blank
        case .text(let s):
            self = .text(s)
        case .number(let n):
            self = n.isFinite ? .number(n) : .error(.num)
        case .boolean(let b):
            self = .boolean(b)
        case .date(let d):
            self = .date(d)
        case .error(let code):
            self = .error(ExcelError(code: code) ?? .value)
        }
    }

    public func toCellValue(treatBlankAsZero: Bool) -> CellValue {
        switch self {
        case .blank:
            return treatBlankAsZero ? .number(0.0) : .blank
        case .number(let n):
            return n.isFinite ? .number(n) : .error(ExcelError.num.rawValue)
        case .text(let s):
            return .text(s)
        case .boolean(let b):
            return .boolean(b)
        case .date(let d):
            return .date(d)
        case .error(let e):
            return .error(e.rawValue)
        }
    }
}

public struct ReferenceArea: Equatable, Hashable, Sendable {
    public var startSheetIndex: Int
    public var endSheetIndex: Int
    public var rawRange: CellRange
    public var isFullColumn: Bool
    public var isFullRow: Bool

    public init(
        startSheetIndex: Int,
        endSheetIndex: Int,
        rawRange: CellRange,
        isFullColumn: Bool = false,
        isFullRow: Bool = false
    ) {
        self.startSheetIndex = startSheetIndex
        self.endSheetIndex = endSheetIndex
        self.rawRange = rawRange.normalized
        self.isFullColumn = isFullColumn
        self.isFullRow = isFullRow
    }

    public var sheetRange: ClosedRange<Int> {
        min(startSheetIndex, endSheetIndex)...max(startSheetIndex, endSheetIndex)
    }

    public var is3D: Bool {
        startSheetIndex != endSheetIndex
    }
}

public struct EvaluatedReference: Equatable, Sendable {
    public var areas: [ReferenceArea]

    public init(areas: [ReferenceArea]) {
        self.areas = areas
    }

    public init(area: ReferenceArea) {
        self.areas = [area]
    }
}

public struct LambdaClosure: Equatable, Sendable {
    public var parameters: [String]
    public var body: FormulaAST
    public var capturedSheetIndex: Int
    public var capturedBindings: [String: FormulaValue]

    public init(
        parameters: [String],
        body: FormulaAST,
        capturedSheetIndex: Int,
        capturedBindings: [String: FormulaValue]
    ) {
        self.parameters = parameters
        self.body = body
        self.capturedSheetIndex = capturedSheetIndex
        self.capturedBindings = capturedBindings
    }
}

public indirect enum FormulaValue: Equatable, Sendable {
    case omitted
    case scalar(ScalarValue)
    case array([[ScalarValue]])
    case reference(EvaluatedReference)
    case lambda(LambdaClosure)
}

// MARK: - Workbook Public Formula API

extension Workbook {
    private func mergedFormulaOptions(_ base: FormulaEvaluationOptions) -> FormulaEvaluationOptions {
        var merged = base
        for (name, expr) in definedNames where merged.definedNames[name] == nil {
            merged.definedNames[name] = expr
        }
        for sheet in sheets {
            for (name, expr) in sheet.definedNames where merged.sheetDefinedNames[sheet.name]?[name] == nil {
                merged.sheetDefinedNames[sheet.name, default: [:]][name] = expr
            }
            for table in sheet.tables where !merged.tables.contains(where: { $0.name.caseInsensitiveCompare(table.name) == .orderedSame }) {
                merged.tables.append(table)
            }
        }
        return merged
    }

    public mutating func recalculate(options: FormulaEvaluationOptions = .init()) {
        var engine = FormulaEvaluationEngine(workbook: self, options: mergedFormulaOptions(options))
        engine.recalculateAll()
        self = engine.workbook
    }

    public func evaluate(
        formula: String,
        onSheet sheetIndex: Int = 0,
        at address: CellAddress? = nil,
        options: FormulaEvaluationOptions = .init()
    ) -> CellValue {
        var engine = FormulaEvaluationEngine(workbook: self, options: mergedFormulaOptions(options))
        let result = engine.evaluateAdHoc(formula: formula, sheetIndex: sheetIndex, address: address)
        let matrix = engine.valueToMatrix(result)
        let topLeft = matrix.first?.first ?? .blank
        return topLeft.toCellValue(treatBlankAsZero: true)
    }

    public func evaluateArray(
        formula: String,
        onSheet sheetIndex: Int = 0,
        at address: CellAddress? = nil,
        options: FormulaEvaluationOptions = .init()
    ) -> [[CellValue]] {
        var engine = FormulaEvaluationEngine(workbook: self, options: mergedFormulaOptions(options))
        let result = engine.evaluateAdHoc(formula: formula, sheetIndex: sheetIndex, address: address)
        let matrix = engine.valueToMatrix(result)
        return matrix.map { row in
            row.map { $0.toCellValue(treatBlankAsZero: true) }
        }
    }
}

// MARK: - Excel Date Serial System (1900 Leap-Bug & 1904 Compatible)

public enum ExcelDateConverter {
    public struct DateTimeParts: Equatable, Sendable {
        public let year: Int
        public let month: Int
        public let day: Int
        public let hour: Int
        public let minute: Int
        public let second: Int
    }

    private static let secondsPerDay: Double = 86_400.0
    // 1899-12-31 00:00:00 UTC => -2209075200 seconds since 1970-01-01 00:00:00 UTC
    private static let epoch1900ZeroTimestamp: TimeInterval = -2_209_075_200.0
    // 1904-01-01 00:00:00 UTC => -2082844800 seconds since 1970-01-01 00:00:00 UTC
    private static let epoch1904ZeroTimestamp: TimeInterval = -2_082_844_800.0

    public static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    public static func dateToSerial(_ date: Date, uses1904: Bool) -> Double {
        let ts = date.timeIntervalSince1970
        if uses1904 {
            return (ts - epoch1904ZeroTimestamp) / secondsPerDay
        }
        let rawDays = (ts - epoch1900ZeroTimestamp) / secondsPerDay
        // Dates on or after 1900-03-01 (rawDays >= 60) shift by +1 for Excel's fictional 1900-02-29 (serial 60)
        if rawDays >= 60.0 {
            return rawDays + 1.0
        }
        return rawDays
    }

    public static func serialToDate(_ serial: Double, uses1904: Bool) -> Date? {
        guard serial.isFinite, serial >= 0 else { return nil }
        if uses1904 {
            return Date(timeIntervalSince1970: epoch1904ZeroTimestamp + serial * secondsPerDay)
        }
        let adjusted = serial >= 61.0 ? (serial - 1.0) : (serial >= 60.0 ? 59.0 + (serial - 60.0) : serial)
        return Date(timeIntervalSince1970: epoch1900ZeroTimestamp + adjusted * secondsPerDay)
    }

    public static func makeSerial(year: Int, month: Int, day: Int, uses1904: Bool) -> Result<Double, ExcelError> {
        var y = year
        if y >= 0 && y < 1900 {
            y += 1900
        }
        guard y >= 1900 && y <= 9999 else {
            return .failure(.num)
        }

        let cal = utcCalendar()
        var comps = DateComponents()
        comps.year = y
        comps.month = month
        comps.day = day
        comps.hour = 0
        comps.minute = 0
        comps.second = 0

        // Special-case exact fictional leap day 1900-02-29 when requested directly
        if !uses1904 && y == 1900 && month == 2 && day == 29 {
            return .success(60.0)
        }

        guard let dt = cal.date(from: comps) else {
            return .failure(.num)
        }
        let serial = floor(dateToSerial(dt, uses1904: uses1904) + 1e-9)
        if serial < 0 {
            return .failure(.num)
        }
        return .success(serial)
    }

    public static func components(fromSerial serial: Double, uses1904: Bool) -> Result<DateTimeParts, ExcelError> {
        guard serial.isFinite && serial >= 0 else {
            return .failure(.num)
        }
        var wholeDays = Int(floor(serial + 1e-11))
        let frac = max(0.0, serial - Double(wholeDays))
        var totalSeconds = Int((frac * secondsPerDay).rounded())
        if totalSeconds >= 86_400 {
            wholeDays += 1
            totalSeconds -= 86_400
        }
        let hour = (totalSeconds / 3600) % 24
        let minute = (totalSeconds % 3600) / 60
        let second = totalSeconds % 60

        let cal = utcCalendar()
        if !uses1904 {
            if wholeDays == 0 {
                return .success(DateTimeParts(year: 1900, month: 1, day: 0, hour: hour, minute: minute, second: second))
            }
            if wholeDays == 60 {
                return .success(DateTimeParts(year: 1900, month: 2, day: 29, hour: hour, minute: minute, second: second))
            }
            let dayOffset = wholeDays > 60 ? (wholeDays - 1) : wholeDays
            let dt = Date(timeIntervalSince1970: epoch1900ZeroTimestamp + Double(dayOffset) * secondsPerDay)
            let c = cal.dateComponents([.year, .month, .day], from: dt)
            return .success(DateTimeParts(
                year: c.year ?? 1900,
                month: c.month ?? 1,
                day: c.day ?? 1,
                hour: hour,
                minute: minute,
                second: second
            ))
        } else {
            let dt = Date(timeIntervalSince1970: epoch1904ZeroTimestamp + Double(wholeDays) * secondsPerDay)
            let c = cal.dateComponents([.year, .month, .day], from: dt)
            return .success(DateTimeParts(
                year: c.year ?? 1904,
                month: c.month ?? 1,
                day: c.day ?? 1,
                hour: hour,
                minute: minute,
                second: second
            ))
        }
    }

    public static func parseDateString(_ text: String, uses1904: Bool) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Split optional date + time parts
        let formats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy/MM/dd HH:mm",
            "yyyy/MM/dd",
            "MM/dd/yyyy HH:mm:ss",
            "MM/dd/yyyy HH:mm",
            "MM/dd/yyyy",
            "M/d/yyyy",
            "d-MMM-yyyy",
            "dd-MMM-yyyy",
            "MMM d, yyyy",
            "MMMM d, yyyy"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for fmt in formats {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: trimmed) {
                let s = dateToSerial(d, uses1904: uses1904)
                if s >= 0 { return s }
            }
        }
        return nil
    }

    public static func parseTimeString(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Handle full datetime string -> return fractional time portion
        let dtFormats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy/MM/dd HH:mm",
            "MM/dd/yyyy HH:mm:ss",
            "MM/dd/yyyy HH:mm"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for fmt in dtFormats {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: trimmed) {
                let cal = utcCalendar()
                let c = cal.dateComponents([.hour, .minute, .second], from: d)
                let hr: Int = c.hour ?? 0
                let mn: Int = c.minute ?? 0
                let sc: Int = c.second ?? 0
                let secs = Double(hr * 3600 + mn * 60 + sc)
                return secs / secondsPerDay
            }
        }

        let timeFormats = [
            "HH:mm:ss.SSS",
            "HH:mm:ss",
            "HH:mm",
            "h:mm:ss a",
            "h:mm a"
        ]
        for fmt in timeFormats {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: trimmed) {
                let cal = utcCalendar()
                let c = cal.dateComponents([.hour, .minute, .second, .nanosecond], from: d)
                let hr: Int = c.hour ?? 0
                let mn: Int = c.minute ?? 0
                let sc: Int = c.second ?? 0
                let ns: Int = c.nanosecond ?? 0
                let secs = Double(hr * 3600 + mn * 60 + sc) + Double(ns) / 1_000_000_000.0
                return secs / secondsPerDay
            }
        }
        return nil
    }
}

// MARK: - Built-in Excel TEXT Format Engine (Default for Formatter Hook)

public enum ExcelTextFormatter {
    private static func zeroPad(_ value: Int, width: Int) -> String {
        let s = String(abs(value))
        let pad = max(0, width - s.count)
        let body = (pad > 0 ? String(repeating: "0", count: pad) : "") + s
        return value < 0 ? ("-" + body) : body
    }
    public static func format(
        value: ScalarValue,
        formatCode: String,
        uses1904: Bool
    ) -> Result<String, ExcelError> {
        switch value {
        case .error(let e):
            return .failure(e)
        case .boolean(let b):
            return .success(b ? "TRUE" : "FALSE")
        case .text(let s):
            let sections = splitFormatSections(formatCode)
            if sections.count >= 4 {
                return .success(applyTextSection(sections[3], text: s))
            } else if sections.count == 1 && sections[0].contains("@") {
                return .success(applyTextSection(sections[0], text: s))
            }
            return .success(s)
        case .blank:
            return formatNumeric(0.0, formatCode: formatCode, uses1904: uses1904)
        case .number(let n):
            return formatNumeric(n, formatCode: formatCode, uses1904: uses1904)
        case .date(let d):
            let serial = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            return formatNumeric(serial, formatCode: formatCode, uses1904: uses1904)
        }
    }

    private static func splitFormatSections(_ code: String) -> [String] {
        var sections: [String] = []
        var cur = ""
        var inQuotes = false
        let chars = Array(code)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\" && i + 1 < chars.count {
                cur.append(c)
                cur.append(chars[i + 1])
                i += 2
                continue
            }
            if c == "\"" {
                inQuotes.toggle()
                cur.append(c)
                i += 1
                continue
            }
            if c == ";" && !inQuotes {
                sections.append(cur)
                cur = ""
                i += 1
                continue
            }
            cur.append(c)
            i += 1
        }
        sections.append(cur)
        return sections
    }

    private static func stripColorAndLocaleTokens(_ section: String) -> String {
        var out = ""
        let chars = Array(section)
        var i = 0
        var inQuotes = false
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                inQuotes.toggle()
                out.append(c)
                i += 1
                continue
            }
            if !inQuotes && c == "[" {
                // Keep elapsed time tokens [h], [hh], [m], [mm], [s], [ss]
                var end = i + 1
                while end < chars.count && chars[end] != "]" { end += 1 }
                if end < chars.count {
                    let inner = String(chars[(i + 1)..<end]).lowercased()
                    if inner == "h" || inner == "hh" || inner == "m" || inner == "mm" || inner == "s" || inner == "ss" {
                        out.append(contentsOf: chars[i...end])
                    }
                    i = end + 1
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func applyTextSection(_ section: String, text: String) -> String {
        let cleaned = stripColorAndLocaleTokens(section)
        var out = ""
        var inQuotes = false
        let chars = Array(cleaned)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                inQuotes.toggle()
                i += 1
                continue
            }
            if !inQuotes && c == "\\" && i + 1 < chars.count {
                out.append(chars[i + 1])
                i += 2
                continue
            }
            if !inQuotes && c == "@" {
                out.append(text)
                i += 1
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func formatNumeric(
        _ number: Double,
        formatCode: String,
        uses1904: Bool
    ) -> Result<String, ExcelError> {
        let trimmedCode = formatCode.trimmingCharacters(in: .whitespaces)
        if trimmedCode.isEmpty || trimmedCode.uppercased() == "GENERAL" {
            return .success(formatGeneralNumber(number))
        }

        let sections = splitFormatSections(formatCode)
        let selectedSection: String
        let valueToFormat: Double
        var prependMinus = false

        if number > 0 {
            selectedSection = sections[0]
            valueToFormat = number
        } else if number < 0 {
            if sections.count >= 2 && !sections[1].isEmpty {
                selectedSection = sections[1]
                valueToFormat = abs(number)
            } else {
                selectedSection = sections[0]
                valueToFormat = abs(number)
                prependMinus = true
            }
        } else {
            if sections.count >= 3 && !sections[2].isEmpty {
                selectedSection = sections[2]
            } else {
                selectedSection = sections[0]
            }
            valueToFormat = 0.0
        }

        let clean = stripColorAndLocaleTokens(selectedSection)
        if isDateOrTimePattern(clean) {
            return formatDateTimePattern(number, pattern: clean, uses1904: uses1904)
        }
        let formatted = formatNumberPattern(valueToFormat, pattern: clean)
        return .success(prependMinus ? ("-" + formatted) : formatted)
    }

    private static func isDateOrTimePattern(_ pattern: String) -> Bool {
        var unquoted = ""
        var inQuotes = false
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" {
                inQuotes.toggle()
                i += 1
                continue
            }
            if !inQuotes && chars[i] == "\\" && i + 1 < chars.count {
                i += 2
                continue
            }
            if !inQuotes {
                unquoted.append(chars[i])
            }
            i += 1
        }
        let lower = unquoted.lowercased()
        if lower.contains("e+") || lower.contains("e-") {
            return false
        }
        return lower.contains("y") || lower.contains("m") || lower.contains("d") ||
               lower.contains("h") || lower.contains("s") || lower.contains("am/pm") || lower.contains("a/p")
    }

    private static func formatDateTimePattern(
        _ serial: Double,
        pattern: String,
        uses1904: Bool
    ) -> Result<String, ExcelError> {
        guard case .success(let parts) = ExcelDateConverter.components(fromSerial: serial, uses1904: uses1904) else {
            return .failure(.value)
        }

        let monthShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let monthFull = [
            "January", "February", "March", "April", "May", "June",
            "July", "August", "September", "October", "November", "December"
        ]
        let weekdayShort = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let weekdayFull = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

        let hasAMPM = pattern.lowercased().contains("am/pm") || pattern.lowercased().contains("a/p")
        let chars = Array(pattern)
        var out = ""
        var i = 0
        var prevWasHour = false

        // Compute weekday index (0=Sunday..6=Saturday); Excel serial 1 (1900-01-01) -> Sunday in Excel due to bug, >=61 accurate
        let wholeDays = Int(floor(serial + 1e-11))
        let wdayIdx: Int
        if uses1904 {
            // 1904-01-01 (serial 0) was Friday (index 5)
            wdayIdx = ((wholeDays + 5) % 7 + 7) % 7
        } else {
            // Excel WEEKDAY(serial, 1) - 1: serial 1 -> Sunday(0)
            wdayIdx = ((wholeDays - 1 + 7000000) % 7)
        }

        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                i += 1
                while i < chars.count && chars[i] != "\"" {
                    out.append(chars[i])
                    i += 1
                }
                if i < chars.count { i += 1 }
                continue
            }
            if c == "\\" && i + 1 < chars.count {
                out.append(chars[i + 1])
                i += 2
                continue
            }
            if c == "[" {
                var end = i + 1
                while end < chars.count && chars[end] != "]" { end += 1 }
                if end < chars.count {
                    let tok = String(chars[(i + 1)..<end]).lowercased()
                    let totalSecs = Int((serial * 86_400.0).rounded())
                    if tok == "h" || tok == "hh" {
                        let hrs = totalSecs / 3600
                        out.append(tok.count == 2 ? zeroPad(hrs, width: 2) : "\(hrs)")
                        prevWasHour = true
                    } else if tok == "m" || tok == "mm" {
                        let mins = totalSecs / 60
                        out.append(tok.count == 2 ? zeroPad(mins, width: 2) : "\(mins)")
                    } else if tok == "s" || tok == "ss" {
                        out.append(tok.count == 2 ? zeroPad(totalSecs, width: 2) : "\(totalSecs)")
                    }
                    i = end + 1
                    continue
                }
            }

            let lowerRest = String(chars[i...]).lowercased()
            if lowerRest.hasPrefix("am/pm") {
                let isPM = parts.hour >= 12
                let rawToken = String(chars[i..<(i + 5)])
                let isUpper = rawToken.first?.isUppercase ?? true
                out.append(isPM ? (isUpper ? "PM" : "pm") : (isUpper ? "AM" : "am"))
                i += 5
                continue
            }
            if lowerRest.hasPrefix("a/p") {
                let isPM = parts.hour >= 12
                let isUpper = chars[i].isUppercase
                out.append(isPM ? (isUpper ? "P" : "p") : (isUpper ? "A" : "a"))
                i += 3
                continue
            }

            let lc = Character(c.lowercased())
            if lc == "y" || lc == "m" || lc == "d" || lc == "h" || lc == "s" {
                var run = 0
                while i + run < chars.count && Character(chars[i + run].lowercased()) == lc {
                    run += 1
                }
                switch lc {
                case "y":
                    if run <= 2 {
                        out.append(zeroPad(parts.year % 100, width: 2))
                    } else {
                        out.append(zeroPad(parts.year, width: 4))
                    }
                    prevWasHour = false
                case "m":
                    // Check if followed by `s` -> minutes! Or preceded by `h` -> minutes!
                    var look = i + run
                    var nextIsSecond = false
                    while look < chars.count {
                        let nc = Character(chars[look].lowercased())
                        if nc == ":" || nc == " " { look += 1; continue }
                        if nc == "s" { nextIsSecond = true }
                        break
                    }
                    if (prevWasHour || nextIsSecond) && run <= 2 {
                        out.append(run == 2 ? zeroPad(parts.minute, width: 2) : "\(parts.minute)")
                        prevWasHour = false
                    } else {
                        let mIdx = max(1, min(12, parts.month)) - 1
                        if run == 1 {
                            out.append("\(parts.month)")
                        } else if run == 2 {
                            out.append(zeroPad(parts.month, width: 2))
                        } else if run == 3 {
                            out.append(monthShort[mIdx])
                        } else if run == 4 {
                            out.append(monthFull[mIdx])
                        } else {
                            out.append(String(monthFull[mIdx].prefix(1)))
                        }
                        prevWasHour = false
                    }
                case "d":
                    if run == 1 {
                        out.append("\(parts.day)")
                    } else if run == 2 {
                        out.append(zeroPad(parts.day, width: 2))
                    } else if run == 3 {
                        out.append(weekdayShort[wdayIdx])
                    } else {
                        out.append(weekdayFull[wdayIdx])
                    }
                    prevWasHour = false
                case "h":
                    var hr = parts.hour
                    if hasAMPM {
                        hr = hr % 12
                        if hr == 0 { hr = 12 }
                    }
                    out.append(run >= 2 ? zeroPad(hr, width: 2) : "\(hr)")
                    prevWasHour = true
                case "s":
                    out.append(run >= 2 ? zeroPad(parts.second, width: 2) : "\(parts.second)")
                    prevWasHour = false
                default:
                    break
                }
                i += run
                continue
            }

            out.append(c)
            i += 1
        }
        return .success(out)
    }

    private static func formatNumberPattern(_ rawValue: Double, pattern: String) -> String {
        // Extract literal prefixes/suffixes and core numeric placeholders
        let chars = Array(pattern)
        var inQuotes = false
        var prefix = ""
        var suffix = ""
        var core = ""
        var seenPlaceholder = false
        var percentCount = 0

        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                inQuotes.toggle()
                i += 1
                while i < chars.count && chars[i] != "\"" {
                    if seenPlaceholder { suffix.append(chars[i]) } else { prefix.append(chars[i]) }
                    i += 1
                }
                if i < chars.count { i += 1 }
                continue
            }
            if !inQuotes && c == "\\" && i + 1 < chars.count {
                if seenPlaceholder { suffix.append(chars[i + 1]) } else { prefix.append(chars[i + 1]) }
                i += 2
                continue
            }
            if !inQuotes && (c == "_" || c == "*") {
                // Layout padding directive `_)` or `* ` -> emit single space for `_x`, ignore `*x`
                if c == "_" && i + 1 < chars.count {
                    if seenPlaceholder { suffix.append(" ") } else { prefix.append(" ") }
                    i += 2
                } else {
                    i += min(2, chars.count - i)
                }
                continue
            }
            if c == "0" || c == "#" || c == "?" || c == "." || c == "," ||
               ((c == "E" || c == "e") && i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-")) {
                seenPlaceholder = true
                core.append(c)
                if c == "E" || c == "e" {
                    core.append(chars[i + 1])
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            if c == "%" {
                percentCount += 1
                if seenPlaceholder { suffix.append("%") } else { prefix.append("%") }
                i += 1
                continue
            }
            if seenPlaceholder {
                suffix.append(c)
            } else {
                prefix.append(c)
            }
            i += 1
        }

        guard !core.isEmpty else {
            return prefix + suffix
        }

        var val = rawValue
        if percentCount > 0 {
            val *= pow(100.0, Double(percentCount))
        }

        // Scientific notation `0.00E+00`
        if let eRange = core.range(of: "E+", options: .caseInsensitive) ?? core.range(of: "E-", options: .caseInsensitive) {
            let mantissaPattern = String(core[..<eRange.lowerBound])
            let expPattern = String(core[eRange.upperBound...])
            let alwaysSign = core[eRange].contains("+")
            let decPlaces: Int
            if let dot = mantissaPattern.firstIndex(of: ".") {
                decPlaces = mantissaPattern[mantissaPattern.index(after: dot)...].filter { $0 == "0" || $0 == "#" }.count
            } else {
                decPlaces = 0
            }
            let expMinDigits = max(1, expPattern.filter { $0 == "0" }.count)
            let exponent = val == 0.0 ? 0 : Int(floor(log10(abs(val))))
            var mantissa = val == 0.0 ? 0.0 : val / pow(10.0, Double(exponent))
            let roundedMantissa = ExcelMathHelpers.roundHalfAwayFromZero(mantissa, digits: decPlaces)
            var adjExp = exponent
            if abs(roundedMantissa) >= 10.0 {
                mantissa = roundedMantissa / 10.0
                adjExp += 1
            } else {
                mantissa = roundedMantissa
            }
            let mStr = String(format: "%.\(decPlaces)f", mantissa)
            let eChar = core[eRange.lowerBound]
            let signStr = adjExp < 0 ? "-" : (alwaysSign ? "+" : "")
            let eDigits = zeroPad(abs(adjExp), width: expMinDigits)
            return "\(prefix)\(mStr)\(eChar)\(signStr)\(eDigits)\(suffix)"
        }

        // Trailing commas scale by 1000 per comma
        var trimmedCore = core
        var trailingCommas = 0
        while trimmedCore.last == "," {
            trailingCommas += 1
            trimmedCore.removeLast()
        }
        if trailingCommas > 0 {
            val /= pow(1000.0, Double(trailingCommas))
        }

        let usesGrouping = trimmedCore.contains(",")
        let cleanCore = trimmedCore.replacingOccurrences(of: ",", with: "")
        let parts = cleanCore.split(separator: ".", omittingEmptySubsequences: false)
        let intPattern = parts.first.map(String.init) ?? "0"
        let fracPattern = parts.count > 1 ? String(parts[1]) : ""

        let maxDecimals = fracPattern.filter { $0 == "0" || $0 == "#" || $0 == "?" }.count
        let minDecimals = fracPattern.filter { $0 == "0" }.count
        let minIntDigits = intPattern.filter { $0 == "0" }.count

        let rounded = ExcelMathHelpers.roundHalfAwayFromZero(val, digits: maxDecimals)
        let formattedFixed = String(format: "%.\(maxDecimals)f", abs(rounded))
        let numParts = formattedFixed.split(separator: ".", omittingEmptySubsequences: false)
        var intDigits = String(numParts[0])
        var fracDigits = numParts.count > 1 ? String(numParts[1]) : ""

        if minIntDigits == 0 && intDigits == "0" {
            intDigits = ""
        } else if intDigits.count < minIntDigits {
            intDigits = String(repeating: "0", count: minIntDigits - intDigits.count) + intDigits
        }

        if usesGrouping && intDigits.count > 3 {
            var grouped = ""
            let rev = Array(intDigits.reversed())
            for idx in 0..<rev.count {
                if idx > 0 && idx % 3 == 0 { grouped.append(",") }
                grouped.append(rev[idx])
            }
            intDigits = String(grouped.reversed())
        }

        while fracDigits.count > minDecimals && fracDigits.last == "0" {
            fracDigits.removeLast()
        }

        let numberBody = fracDigits.isEmpty
            ? (cleanCore.hasSuffix(".") ? (intDigits + ".") : intDigits)
            : "\(intDigits).\(fracDigits)"
        return prefix + numberBody + suffix
    }

    public static func formatGeneralNumber(_ n: Double) -> String {
        if !n.isFinite { return ExcelError.num.rawValue }
        if n == 0.0 { return "0" }
        let roundedInt = n.rounded()
        if abs(n - roundedInt) < 1e-12 && abs(n) < 1e15 {
            return String(format: "%.0f", roundedInt == 0 ? 0.0 : roundedInt)
        }
        let formatted = String(format: "%.15g", n)
        return formatted
    }
}

// MARK: - Shared Math & Wildcard Criteria Engine

public enum ExcelMathHelpers {
    public static func roundHalfAwayFromZero(_ x: Double, digits: Int) -> Double {
        guard x.isFinite else { return x }
        if x == 0.0 { return 0.0 }
        let sign = x < 0 ? -1.0 : 1.0
        let ax = abs(x)
        if digits == 0 {
            return sign * floor(ax + 0.5 + 1e-14)
        } else if digits > 0 {
            if digits > 15 { return x }
            let factor = pow(10.0, Double(digits))
            let scaled = ax * factor
            guard scaled.isFinite else { return x }
            // Guard against binary float under-representation like 2.675 * 100 = 267.49999999999994
            let nudged = scaled + 1e-12 * max(1.0, abs(scaled) * 1e-3)
            return sign * (floor(nudged + 0.5) / factor)
        } else {
            let factor = pow(10.0, Double(-digits))
            let scaled = ax / factor
            return sign * (floor(scaled + 0.5 + 1e-14) * factor)
        }
    }

    public static func roundAwayFromZero(_ x: Double, digits: Int) -> Double {
        guard x.isFinite, x != 0.0 else { return 0.0 }
        let sign = x < 0 ? -1.0 : 1.0
        let ax = abs(x)
        if digits == 0 {
            return sign * ceil(ax - 1e-14)
        } else if digits > 0 {
            if digits > 15 { return x }
            let factor = pow(10.0, Double(digits))
            return sign * (ceil(ax * factor - 1e-12) / factor)
        } else {
            let factor = pow(10.0, Double(-digits))
            return sign * (ceil(ax / factor - 1e-14) * factor)
        }
    }

    public static func roundTowardZero(_ x: Double, digits: Int) -> Double {
        guard x.isFinite, x != 0.0 else { return 0.0 }
        let sign = x < 0 ? -1.0 : 1.0
        let ax = abs(x)
        if digits == 0 {
            return sign * floor(ax + 1e-14)
        } else if digits > 0 {
            if digits > 15 { return x }
            let factor = pow(10.0, Double(digits))
            return sign * (floor(ax * factor + 1e-12) / factor)
        } else {
            let factor = pow(10.0, Double(-digits))
            return sign * (floor(ax / factor + 1e-14) * factor)
        }
    }
}

public struct CriteriaMatcher: Sendable {
    private enum OperatorKind: Sendable {
        case equal
        case notEqual
        case lessThan
        case lessOrEqual
        case greaterThan
        case greaterOrEqual
    }

    private enum Target: Sendable {
        case emptyOnly            // `"="` matches strictly blank cells
        case nonEmptyOnly         // `"<>"` matches non-blank cells
        case emptyOrEmptyString   // `""` matches blank cells OR `""` text cells
        case number(Double)
        case boolean(Bool)
        case error(ExcelError)
        case text(pattern: String, hasWildcard: Bool)
    }

    private let op: OperatorKind
    private let target: Target
    private let uses1904: Bool

    public init(criteria: ScalarValue, uses1904DateSystem: Bool = false) {
        self.uses1904 = uses1904DateSystem
        switch criteria {
        case .blank:
            // Unquoted blank argument (e.g. reference to empty cell in COUNTIF(range, B1)) matches 0 or blank?
            // In Excel, COUNTIF(range, "") matches blank/empty-string, while COUNTIF(range, EmptyCell) matches 0!
            // However if empty string "", handled in .text("") below. For .blank cell criteria, Excel treats as 0!
            self.op = .equal
            self.target = .number(0.0)
        case .number(let n):
            self.op = .equal
            self.target = .number(n)
        case .date(let d):
            self.op = .equal
            self.target = .number(ExcelDateConverter.dateToSerial(d, uses1904: uses1904DateSystem))
        case .boolean(let b):
            self.op = .equal
            self.target = .boolean(b)
        case .error(let e):
            self.op = .equal
            self.target = .error(e)
        case .text(let raw):
            if raw.isEmpty {
                self.op = .equal
                self.target = .emptyOrEmptyString
                return
            }

            // Support leading whitespace before comparison operator (e.g. `" >= 100 "`)
            let ltrimmed = Self.trimLeadingSpaces(raw)
            let parsedOp: OperatorKind
            let rhsRaw: String
            let hadExplicitOperator: Bool

            if ltrimmed.hasPrefix(">=") {
                parsedOp = .greaterOrEqual
                rhsRaw = String(ltrimmed.dropFirst(2))
                hadExplicitOperator = true
            } else if ltrimmed.hasPrefix("<=") {
                parsedOp = .lessOrEqual
                rhsRaw = String(ltrimmed.dropFirst(2))
                hadExplicitOperator = true
            } else if ltrimmed.hasPrefix("<>") {
                parsedOp = .notEqual
                rhsRaw = String(ltrimmed.dropFirst(2))
                hadExplicitOperator = true
            } else if ltrimmed.hasPrefix(">") {
                parsedOp = .greaterThan
                rhsRaw = String(ltrimmed.dropFirst(1))
                hadExplicitOperator = true
            } else if ltrimmed.hasPrefix("<") {
                parsedOp = .lessThan
                rhsRaw = String(ltrimmed.dropFirst(1))
                hadExplicitOperator = true
            } else if ltrimmed.hasPrefix("=") {
                parsedOp = .equal
                rhsRaw = String(ltrimmed.dropFirst(1))
                hadExplicitOperator = true
            } else {
                parsedOp = .equal
                rhsRaw = raw
                hadExplicitOperator = false
            }

            self.op = parsedOp
            if hadExplicitOperator && rhsRaw.isEmpty {
                if parsedOp == .equal {
                    self.target = .emptyOnly
                } else if parsedOp == .notEqual {
                    self.target = .nonEmptyOnly
                } else {
                    self.target = .text(pattern: "", hasWildcard: false)
                }
                return
            }

            let trimmedRHS = rhsRaw.trimmingCharacters(in: .whitespaces)
            let upperRHS = trimmedRHS.uppercased()
            if upperRHS == "TRUE" {
                self.target = .boolean(true)
            } else if upperRHS == "FALSE" {
                self.target = .boolean(false)
            } else if let err = ExcelError(code: trimmedRHS) {
                self.target = .error(err)
            } else if let num = Self.parseCriteriaNumber(trimmedRHS, uses1904: uses1904DateSystem) {
                self.target = .number(num)
            } else {
                let pat = hadExplicitOperator ? rhsRaw : raw
                self.target = .text(pattern: pat, hasWildcard: Self.containsUnescapedWildcard(pat))
            }
        }
    }

    public func matches(_ candidate: ScalarValue) -> Bool {
        switch target {
        case .emptyOnly:
            return candidate == .blank
        case .nonEmptyOnly:
            return candidate != .blank
        case .emptyOrEmptyString:
            switch candidate {
            case .blank: return true
            case .text(let s): return s.isEmpty
            default: return false
            }
        case .error(let targetErr):
            if case .error(let candErr) = candidate {
                return op == .notEqual ? (candErr != targetErr) : (candErr == targetErr)
            }
            return op == .notEqual
        case .boolean(let targetBool):
            if case .boolean(let candBool) = candidate {
                return compareBooleans(candBool, targetBool)
            }
            return op == .notEqual
        case .number(let targetNum):
            let candNumOpt: Double?
            switch candidate {
            case .number(let n):
                candNumOpt = n
            case .date(let d):
                candNumOpt = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            case .text(let s) where op == .equal || op == .notEqual:
                // Excel COUNTIF(A1:A5, "100") matches both number 100 and text "100"
                candNumOpt = Double(s.trimmingCharacters(in: .whitespaces))
            default:
                candNumOpt = nil
            }
            guard let candNum = candNumOpt else {
                return op == .notEqual
            }
            return compareNumbers(candNum, targetNum)
        case .text(let pattern, let hasWildcard):
            if hasWildcard && (op == .equal || op == .notEqual) {
                guard case .text(let candStr) = candidate else {
                    return op == .notEqual
                }
                let matched = Self.wildcardMatch(text: candStr, pattern: pattern)
                return op == .equal ? matched : !matched
            }
            let unescaped = Self.unescapeWildcards(pattern)
            guard case .text(let candStr) = candidate else {
                if candidate == .blank && unescaped.isEmpty {
                    return op == .equal || op == .lessOrEqual || op == .greaterOrEqual
                }
                return op == .notEqual
            }
            let cmp = candStr.lowercased().compare(unescaped.lowercased())
            switch op {
            case .equal: return cmp == .orderedSame
            case .notEqual: return cmp != .orderedSame
            case .lessThan: return cmp == .orderedAscending
            case .lessOrEqual: return cmp == .orderedAscending || cmp == .orderedSame
            case .greaterThan: return cmp == .orderedDescending
            case .greaterOrEqual: return cmp == .orderedDescending || cmp == .orderedSame
            }
        }
    }

    private func compareNumbers(_ a: Double, _ b: Double) -> Bool {
        let diff = a - b
        let eq = abs(diff) <= 1e-12 * max(1.0, max(abs(a), abs(b)))
        switch op {
        case .equal: return eq
        case .notEqual: return !eq
        case .lessThan: return !eq && a < b
        case .lessOrEqual: return eq || a < b
        case .greaterThan: return !eq && a > b
        case .greaterOrEqual: return eq || a > b
        }
    }

    private func compareBooleans(_ a: Bool, _ b: Bool) -> Bool {
        let ai = a ? 1 : 0
        let bi = b ? 1 : 0
        switch op {
        case .equal: return ai == bi
        case .notEqual: return ai != bi
        case .lessThan: return ai < bi
        case .lessOrEqual: return ai <= bi
        case .greaterThan: return ai > bi
        case .greaterOrEqual: return ai >= bi
        }
    }

    private static func trimLeadingSpaces(_ s: String) -> String {
        var idx = s.startIndex
        while idx < s.endIndex && s[idx] == " " {
            idx = s.index(after: idx)
        }
        return String(s[idx...])
    }

    private static func parseCriteriaNumber(_ s: String, uses1904: Bool) -> Double? {
        guard !s.isEmpty else { return nil }
        if s.hasSuffix("%"), let pct = Double(s.dropLast().trimmingCharacters(in: .whitespaces)), pct.isFinite {
            return pct / 100.0
        }
        if let n = Double(s), n.isFinite {
            return n
        }
        if let dt = ExcelDateConverter.parseDateString(s, uses1904: uses1904) {
            return dt
        }
        return nil
    }

    public static func containsUnescapedWildcard(_ pattern: String) -> Bool {
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            if chars[i] == "~" && i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == "*" || chars[i] == "?" {
                return true
            }
            i += 1
        }
        return false
    }

    public static func unescapeWildcards(_ pattern: String) -> String {
        let chars = Array(pattern)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "~" && i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "*" || next == "?" || next == "~" {
                    out.append(next)
                    i += 2
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private enum PatternAtom {
        case star
        case anyOne
        case literal(Character)
    }

    private static func compilePattern(_ pattern: String) -> [PatternAtom] {
        let chars = Array(pattern.lowercased())
        var atoms: [PatternAtom] = []
        var i = 0
        while i < chars.count {
            if chars[i] == "~" && i + 1 < chars.count {
                atoms.append(.literal(chars[i + 1]))
                i += 2
            } else if chars[i] == "*" {
                if atoms.last.map({ if case .star = $0 { return true } else { return false } }) != true {
                    atoms.append(.star)
                }
                i += 1
            } else if chars[i] == "?" {
                atoms.append(.anyOne)
                i += 1
            } else {
                atoms.append(.literal(chars[i]))
                i += 1
            }
        }
        return atoms
    }

    public static func wildcardMatch(text: String, pattern: String) -> Bool {
        let t = Array(text.lowercased())
        let p = compilePattern(pattern)
        var ti = 0
        var pi = 0
        var starIdx: Int?
        var matchAfterStar = 0

        while ti < t.count {
            if pi < p.count {
                switch p[pi] {
                case .anyOne:
                    ti += 1
                    pi += 1
                    continue
                case .literal(let ch) where ch == t[ti]:
                    ti += 1
                    pi += 1
                    continue
                case .star:
                    starIdx = pi
                    matchAfterStar = ti
                    pi += 1
                    continue
                default:
                    break
                }
            }
            if let sIdx = starIdx {
                pi = sIdx + 1
                matchAfterStar += 1
                ti = matchAfterStar
            } else {
                return false
            }
        }

        while pi < p.count {
            if case .star = p[pi] {
                pi += 1
            } else {
                break
            }
        }
        return pi == p.count
    }

    // Substring wildcard search (1-based start index) for Excel `SEARCH`
    public static func wildcardSearchSubstring(
        findPattern: String,
        withinText: String,
        startOneBased: Int
    ) -> Int? {
        let textChars = Array(withinText.lowercased())
        guard startOneBased >= 1 else { return nil }
        let startZero = startOneBased - 1
        if findPattern.isEmpty {
            return startZero <= textChars.count ? startOneBased : nil
        }
        guard startZero <= textChars.count else { return nil }
        let atoms = compilePattern(findPattern)

        for candidateStart in startZero...textChars.count
            where matchesPrefix(text: textChars, from: candidateStart, atoms: atoms, atomIdx: 0) {
            return candidateStart + 1
        }
        return nil
    }

    private static func matchesPrefix(
        text: [Character],
        from ti: Int,
        atoms: [PatternAtom],
        atomIdx: Int
    ) -> Bool {
        var tIdx = ti
        var pIdx = atomIdx
        while pIdx < atoms.count {
            switch atoms[pIdx] {
            case .star:
                if pIdx + 1 == atoms.count { return true }
                for nextT in tIdx...text.count
                    where matchesPrefix(text: text, from: nextT, atoms: atoms, atomIdx: pIdx + 1) {
                    return true
                }
                return false
            case .anyOne:
                guard tIdx < text.count else { return false }
                tIdx += 1
                pIdx += 1
            case .literal(let ch):
                guard tIdx < text.count && text[tIdx] == ch else { return false }
                tIdx += 1
                pIdx += 1
            }
        }
        return true
    }
}

// MARK: - Core Evaluation Engine (3-Color DFS, Iterative Convergence & Spilling)

struct CellCoordinate: Hashable, Sendable {
    let sheetIndex: Int
    let address: CellAddress
}

struct EvaluationContext: Sendable {
    let sheetIndex: Int
    let currentAddress: CellAddress?
    var localBindings: [String: FormulaValue]

    init(sheetIndex: Int, currentAddress: CellAddress?, localBindings: [String: FormulaValue] = [:]) {
        self.sheetIndex = sheetIndex
        self.currentAddress = currentAddress
        self.localBindings = localBindings
    }
}

struct SheetUsedDimensions: Sendable {
    var maxRow: Int
    var maxColumn: Int
}

struct FormulaEvaluationEngine {
    enum VisitState {
        case unvisited // White
        case visiting  // Gray
        case visited   // Black
    }

    var workbook: Workbook
    let options: FormulaEvaluationOptions
    private let parser = FormulaParser()

    private var astCache: [String: Result<FormulaAST, ExcelError>] = [:]
    private var visitStates: [CellCoordinate: VisitState] = [:]
    private var activeCycleNodes: Set<CellCoordinate> = []
    private var activeNamedStack: Set<String> = []
    private var spillRanges: [CellCoordinate: CellRange] = [:]
    private var spilledTargets: Set<CellCoordinate> = []
    private var preExistingNonBlankStaticCells: Set<CellCoordinate> = []
    private var sheetDimensions: [Int: SheetUsedDimensions] = [:]
    private var isIterativePass: Bool = false
    var lambdaCallDepth: Int = 0

    init(workbook: Workbook, options: FormulaEvaluationOptions) {
        self.workbook = workbook
        self.options = options
        rebuildSheetMetadata()
    }

    private mutating func rebuildSheetMetadata() {
        sheetDimensions.removeAll(keepingCapacity: true)
        preExistingNonBlankStaticCells.removeAll(keepingCapacity: true)

        for (sIdx, sheet) in workbook.sheets.enumerated() {
            var maxR = 1
            var maxC = 1
            for (addr, cell) in sheet.cells {
                let hasFormula = (cell.formula?.trimmingCharacters(in: .whitespaces).isEmpty == false)
                if hasFormula || cell.value != .blank {
                    if addr.row > maxR { maxR = addr.row }
                    if addr.column > maxC { maxC = addr.column }
                }
                if !hasFormula && cell.value != .blank {
                    preExistingNonBlankStaticCells.insert(CellCoordinate(sheetIndex: sIdx, address: addr))
                }
            }
            // Include any registered table extents on this sheet
            for table in options.tables where table.sheetName.caseInsensitiveCompare(sheet.name) == .orderedSame {
                let norm = table.range.normalized
                if norm.end.row > maxR { maxR = norm.end.row }
                if norm.end.column > maxC { maxC = norm.end.column }
            }
            sheetDimensions[sIdx] = SheetUsedDimensions(maxRow: maxR, maxColumn: maxC)
        }
    }

    func usedDimensions(forSheet sheetIndex: Int) -> SheetUsedDimensions {
        sheetDimensions[sheetIndex] ?? SheetUsedDimensions(maxRow: 1, maxColumn: 1)
    }

    // MARK: - Full Workbook Recalculation

    mutating func recalculateAll() {
        // Collect all formula cells in deterministic sheet -> row -> column order
        var formulaCoords: [CellCoordinate] = []
        for (sIdx, sheet) in workbook.sheets.enumerated() {
            let sortedAddrs = sheet.cells.keys.sorted()
            for addr in sortedAddrs {
                if let f = sheet.cells[addr]?.formula, !f.trimmingCharacters(in: .whitespaces).isEmpty {
                    formulaCoords.append(CellCoordinate(sheetIndex: sIdx, address: addr))
                }
            }
        }

        if let iterOpts = options.iterativeCalculation {
            runIterativeRecalculation(formulaCoords: formulaCoords, iterativeOptions: iterOpts)
        } else {
            visitStates.removeAll(keepingCapacity: true)
            activeCycleNodes.removeAll(keepingCapacity: true)
            spillRanges.removeAll(keepingCapacity: true)
            spilledTargets.removeAll(keepingCapacity: true)
            isIterativePass = false

            for coord in formulaCoords where visitStates[coord, default: .unvisited] == .unvisited {
                _ = evaluateFormulaCellDFS(coord)
            }
        }
    }

    private mutating func runIterativeRecalculation(
        formulaCoords: [CellCoordinate],
        iterativeOptions: IterativeCalculationOptions
    ) {
        isIterativePass = true
        // Seed uninitialized or previously cycle-errored formula cells to 0.0 for fixed-point iteration
        for coord in formulaCoords {
            if let existingVal = workbook.sheets[coord.sheetIndex].cells[coord.address]?.value {
                if existingVal == .blank {
                    workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .number(0.0)
                } else if case .error = existingVal {
                    workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .number(0.0)
                }
            }
        }

        for _ in 0..<iterativeOptions.maxIterations {
            var maxDelta = 0.0
            var anyNonConverged = false

            // Clear spill allocations from prior iteration before re-spilling
            for target in spilledTargets {
                if workbook.sheets[target.sheetIndex].cells[target.address]?.formula == nil &&
                   !preExistingNonBlankStaticCells.contains(target) {
                    workbook.sheets[target.sheetIndex].cells[target.address]?.value = .blank
                }
            }
            spillRanges.removeAll(keepingCapacity: true)
            spilledTargets.removeAll(keepingCapacity: true)

            for coord in formulaCoords {
                let prevVal = workbook.sheets[coord.sheetIndex].cells[coord.address]?.value ?? .blank
                guard let formulaStr = workbook.sheets[coord.sheetIndex].cells[coord.address]?.formula else { continue }
                let ctx = EvaluationContext(sheetIndex: coord.sheetIndex, currentAddress: coord.address)
                let evalResult = evaluateFormulaString(formulaStr, context: ctx)
                applyEvaluatedResultToCell(evalResult, at: coord)
                let newVal = workbook.sheets[coord.sheetIndex].cells[coord.address]?.value ?? .blank

                switch (prevVal, newVal) {
                case (.number(let a), .number(let b)):
                    let delta = abs(b - a)
                    if delta > maxDelta { maxDelta = delta }
                    if delta > iterativeOptions.maxChange { anyNonConverged = true }
                default:
                    if prevVal != newVal { anyNonConverged = true }
                }
            }

            if !anyNonConverged && maxDelta <= iterativeOptions.maxChange {
                break
            }
        }
        isIterativePass = false
    }

    mutating func evaluateAdHoc(formula: String, sheetIndex: Int, address: CellAddress?) -> FormulaValue {
        guard sheetIndex >= 0 && sheetIndex < workbook.sheets.count else {
            return .scalar(.error(.ref))
        }
        // Ensure referenced formula cells are up to date via 3-color DFS when read
        let ctx = EvaluationContext(sheetIndex: sheetIndex, currentAddress: address)
        return evaluateFormulaString(formula, context: ctx)
    }

    // MARK: - 3-Color DFS Evaluation of a Formula Cell

    @discardableResult
    mutating func ensureCellEvaluated(_ coord: CellCoordinate) -> Bool {
        guard coord.sheetIndex >= 0 && coord.sheetIndex < workbook.sheets.count else {
            return false
        }
        guard let cell = workbook.sheets[coord.sheetIndex].cells[coord.address],
              let formula = cell.formula,
              !formula.trimmingCharacters(in: .whitespaces).isEmpty else {
            return true
        }
        if isIterativePass {
            return true
        }

        switch visitStates[coord, default: .unvisited] {
        case .visited:
            return true
        case .visiting:
            // Gray node encountered -> circular reference detected!
            activeCycleNodes.insert(coord)
            return false
        case .unvisited:
            return evaluateFormulaCellDFS(coord)
        }
    }

    @discardableResult
    private mutating func evaluateFormulaCellDFS(_ coord: CellCoordinate) -> Bool {
        visitStates[coord] = .visiting
        guard let formulaStr = workbook.sheets[coord.sheetIndex].cells[coord.address]?.formula else {
            visitStates[coord] = .visited
            return true
        }

        let ctx = EvaluationContext(sheetIndex: coord.sheetIndex, currentAddress: coord.address)
        let cycleCountBefore = activeCycleNodes.count
        let result = evaluateFormulaString(formulaStr, context: ctx)

        if activeCycleNodes.contains(coord) || activeCycleNodes.count > cycleCountBefore {
            // Current cell participated in or hit an active cycle
            workbook.sheets[coord.sheetIndex].cells[coord.address]?.value = .error(ExcelError.calc.rawValue)
            activeCycleNodes.remove(coord)
            visitStates[coord] = .visited
            return false
        }

        applyEvaluatedResultToCell(result, at: coord)
        visitStates[coord] = .visited
        return true
    }

    private mutating func applyEvaluatedResultToCell(_ result: FormulaValue, at origin: CellCoordinate) {
        let matrix = valueToMatrix(result)
        let rows = matrix.count
        let cols = matrix.first?.count ?? 1

        if rows <= 1 && cols <= 1 {
            let scalar = matrix.first?.first ?? .blank
            let cellVal = scalar.toCellValue(treatBlankAsZero: true)
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = cellVal
            spillRanges[origin] = CellRange(uncheckedStart: origin.address, end: origin.address)
            return
        }

        // Multi-cell dynamic array -> check spill boundaries and collisions
        let endRow = origin.address.row + rows - 1
        let endCol = origin.address.column + cols - 1
        if endRow > CellAddress.maxRow || endCol > CellAddress.maxColumn {
            workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = .error(ExcelError.spill.rawValue)
            return
        }

        for rOffset in 0..<rows {
            for cOffset in 0..<cols {
                if rOffset == 0 && cOffset == 0 { continue }
                let targetAddr = CellAddress(uncheckedRow: origin.address.row + rOffset, column: origin.address.column + cOffset)
                let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: targetAddr)
                if preExistingNonBlankStaticCells.contains(targetCoord) || spilledTargets.contains(targetCoord) {
                    workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = .error(ExcelError.spill.rawValue)
                    return
                }
                if let existing = workbook.sheets[origin.sheetIndex].cells[targetAddr] {
                    let hasFormula = (existing.formula?.trimmingCharacters(in: .whitespaces).isEmpty == false)
                    if hasFormula || existing.value != .blank {
                        workbook.sheets[origin.sheetIndex].cells[origin.address]?.value = .error(ExcelError.spill.rawValue)
                        return
                    }
                }
            }
        }

        // Spill all cells cleanly
        let endAddr = CellAddress(uncheckedRow: endRow, column: endCol)
        spillRanges[origin] = CellRange(uncheckedStart: origin.address, end: endAddr)

        var maxR = sheetDimensions[origin.sheetIndex]?.maxRow ?? 1
        var maxC = sheetDimensions[origin.sheetIndex]?.maxColumn ?? 1
        if endRow > maxR { maxR = endRow }
        if endCol > maxC { maxC = endCol }
        sheetDimensions[origin.sheetIndex] = SheetUsedDimensions(maxRow: maxR, maxColumn: maxC)

        for rOffset in 0..<rows {
            for cOffset in 0..<cols {
                let targetAddr = CellAddress(uncheckedRow: origin.address.row + rOffset, column: origin.address.column + cOffset)
                let cellVal = matrix[rOffset][cOffset].toCellValue(treatBlankAsZero: true)
                if rOffset == 0 && cOffset == 0 {
                    workbook.sheets[origin.sheetIndex].cells[targetAddr]?.value = cellVal
                } else {
                    let targetCoord = CellCoordinate(sheetIndex: origin.sheetIndex, address: targetAddr)
                    spilledTargets.insert(targetCoord)
                    if workbook.sheets[origin.sheetIndex].cells[targetAddr] != nil {
                        workbook.sheets[origin.sheetIndex].cells[targetAddr]?.value = cellVal
                    } else {
                        workbook.sheets[origin.sheetIndex].cells[targetAddr] = Cell(cellVal)
                    }
                }
            }
        }
    }

    // MARK: - AST Caching & Expression Evaluation

    mutating func parseCached(_ formula: String) -> Result<FormulaAST, ExcelError> {
        if let cached = astCache[formula] {
            return cached
        }
        let parsed: Result<FormulaAST, ExcelError>
        do {
            let ast = try parser.parse(formula)
            parsed = .success(ast)
        } catch let err as FormulaParseError {
            switch err {
            case .emptyFormula:
                parsed = .success(.number(0.0))
            case .invalidErrorLiteral(let s, _):
                parsed = .failure(ExcelError(code: s) ?? .name)
            default:
                parsed = .failure(.value)
            }
        } catch {
            parsed = .failure(.value)
        }
        astCache[formula] = parsed
        return parsed
    }

    mutating func evaluateFormulaString(_ formula: String, context: EvaluationContext) -> FormulaValue {
        switch parseCached(formula) {
        case .success(let ast):
            return evaluateAST(ast, context: context)
        case .failure(let err):
            return .scalar(.error(err))
        }
    }

    mutating func evaluateAST(_ ast: FormulaAST, context: EvaluationContext) -> FormulaValue {
        switch ast {
        case .omitted:
            return .omitted
        case .number(let n):
            return .scalar(n.isFinite ? .number(n) : .error(.num))
        case .string(let s):
            return .scalar(.text(s))
        case .boolean(let b):
            return .scalar(.boolean(b))
        case .error(let e):
            return .scalar(.error(e))

        case .cell(let sheetQual, let address, _, _):
            guard let (sStart, sEnd) = resolveSheetQualifier(sheetQual, defaultSheet: context.sheetIndex) else {
                return .scalar(.error(.ref))
            }
            let area = ReferenceArea(
                startSheetIndex: sStart,
                endSheetIndex: sEnd,
                rawRange: CellRange(uncheckedStart: address, end: address)
            )
            return .reference(EvaluatedReference(area: area))

        case .columnRange(let sheetQual, let c1, _, let c2, _):
            guard let (sStart, sEnd) = resolveSheetQualifier(sheetQual, defaultSheet: context.sheetIndex) else {
                return .scalar(.error(.ref))
            }
            let minC = min(c1, c2)
            let maxC = max(c1, c2)
            let range = CellRange(
                uncheckedStart: CellAddress(uncheckedRow: 1, column: minC),
                end: CellAddress(uncheckedRow: CellAddress.maxRow, column: maxC)
            )
            let area = ReferenceArea(
                startSheetIndex: sStart,
                endSheetIndex: sEnd,
                rawRange: range,
                isFullColumn: true,
                isFullRow: false
            )
            return .reference(EvaluatedReference(area: area))

        case .rowRange(let sheetQual, let r1, _, let r2, _):
            guard let (sStart, sEnd) = resolveSheetQualifier(sheetQual, defaultSheet: context.sheetIndex) else {
                return .scalar(.error(.ref))
            }
            let minR = min(r1, r2)
            let maxR = max(r1, r2)
            let range = CellRange(
                uncheckedStart: CellAddress(uncheckedRow: minR, column: 1),
                end: CellAddress(uncheckedRow: maxR, column: CellAddress.maxColumn)
            )
            let area = ReferenceArea(
                startSheetIndex: sStart,
                endSheetIndex: sEnd,
                rawRange: range,
                isFullColumn: false,
                isFullRow: true
            )
            return .reference(EvaluatedReference(area: area))

        case .named(let sheetQual, let name):
            return resolveNamedIdentifier(sheetQual: sheetQual, name: name, context: context)

        case .structuredReference(let sref):
            return resolveStructuredReference(sref, context: context)

        case .arrayLiteral(let rowsAST):
            var matrix: [[ScalarValue]] = []
            matrix.reserveCapacity(rowsAST.count)
            for rowAST in rowsAST {
                var rowVals: [ScalarValue] = []
                rowVals.reserveCapacity(rowAST.count)
                for elemAST in rowAST {
                    let v = evaluateAST(elemAST, context: context)
                    rowVals.append(singleScalar(from: v, context: context))
                }
                matrix.append(rowVals)
            }
            return .array(matrix)

        case .spillRange(let inner):
            let evaluated = evaluateAST(inner, context: context)
            return resolveSpillOperator(on: evaluated)

        case .unary(let op, let inner):
            let val = evaluateAST(inner, context: context)
            return applyUnaryOperator(op, to: val)

        case .percent(let inner):
            let val = evaluateAST(inner, context: context)
            let uses1904 = workbook.uses1904DateSystem
            return liftUnary(val) { scalar in
                switch Self.staticCoerceNumber(scalar, uses1904: uses1904) {
                case .success(let n):
                    let res = n / 100.0
                    return res.isFinite ? .number(res) : .error(.num)
                case .failure(let err):
                    return .error(err)
                }
            }

        case .binary(let op, let lhsAST, let rhsAST):
            let lhs = evaluateAST(lhsAST, context: context)
            let rhs = evaluateAST(rhsAST, context: context)
            return applyBinaryOperator(op, lhs: lhs, rhs: rhs)

        case .functionCall(let name, let args):
            return evaluateFunction(name: name, arguments: args, context: context)

        case .invocation(let calleeAST, let argASTs):
            let calleeVal = evaluateAST(calleeAST, context: context)
            if case .scalar(.error(let e)) = calleeVal {
                return .scalar(.error(e))
            }
            guard case .lambda(let closure) = calleeVal else {
                return .scalar(.error(.value))
            }
            let evaluatedArgs = argASTs.map { arg -> FormulaValue in
                arg == .omitted ? .omitted : evaluateAST(arg, context: context)
            }
            return invokeLambda(closure, arguments: evaluatedArgs, currentAddress: context.currentAddress)
        }
    }

    mutating func invokeLambda(
        _ closure: LambdaClosure,
        arguments: [FormulaValue],
        currentAddress: CellAddress?
    ) -> FormulaValue {
        guard arguments.count <= closure.parameters.count else {
            return .scalar(.error(.value))
        }
        guard lambdaCallDepth < 128 else {
            return .scalar(.error(.num))
        }
        var bindings = closure.capturedBindings
        for (idx, paramName) in closure.parameters.enumerated() {
            if idx < arguments.count {
                bindings[paramName] = arguments[idx]
            } else {
                bindings[paramName] = .omitted
            }
        }
        let callCtx = EvaluationContext(
            sheetIndex: closure.capturedSheetIndex,
            currentAddress: currentAddress,
            localBindings: bindings
        )
        lambdaCallDepth += 1
        defer { lambdaCallDepth -= 1 }
        return evaluateAST(closure.body, context: callCtx)
    }

    // MARK: - Sheet, Named Range, Structured Reference, and Spill Resolution

    func findSheetIndex(named name: String) -> Int? {
        workbook.sheets.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func resolveSheetQualifier(_ qualifier: SheetQualifier?, defaultSheet: Int) -> (Int, Int)? {
        guard let qualifier else {
            guard defaultSheet >= 0 && defaultSheet < workbook.sheets.count else { return nil }
            return (defaultSheet, defaultSheet)
        }
        switch qualifier {
        case .single(let name):
            if let exact = findSheetIndex(named: name) {
                return (exact, exact)
            }
            // Excel XML stores quoted 3D sheet ranges as `'Sheet 1:Sheet 3'!A1`
            if let colonIdx = name.firstIndex(of: ":") {
                let first = String(name[..<colonIdx])
                let second = String(name[name.index(after: colonIdx)...])
                if let s1 = findSheetIndex(named: first), let s2 = findSheetIndex(named: second) {
                    return (s1, s2)
                }
            }
            return nil
        case .range(let startName, let endName):
            guard let s1 = findSheetIndex(named: startName),
                  let s2 = findSheetIndex(named: endName) else {
                return nil
            }
            return (s1, s2)
        }
    }

    private mutating func resolveNamedIdentifier(
        sheetQual: SheetQualifier?,
        name: String,
        context: EvaluationContext
    ) -> FormulaValue {
        let upper = name.uppercased()

        // 1. Lexical LET bindings (only when unqualified)
        if sheetQual == nil, let bound = context.localBindings[upper] {
            return bound
        }

        // 2. Target sheet for scoped defined names
        let targetSheetIndex: Int
        if let sheetQual {
            guard case .single(let sName) = sheetQual, let sIdx = findSheetIndex(named: sName) else {
                return .scalar(.error(.name))
            }
            targetSheetIndex = sIdx
        } else {
            targetSheetIndex = context.sheetIndex
        }

        let cycleKey = "\(targetSheetIndex)::\(upper)"
        if activeNamedStack.contains(cycleKey) {
            return .scalar(.error(.calc))
        }

        // Look up sheet-scoped defined name first, then workbook-scoped defined name
        var foundFormula: String?
        if targetSheetIndex >= 0 && targetSheetIndex < workbook.sheets.count {
            let sheetName = workbook.sheets[targetSheetIndex].name
            if let sheetMapEntry = options.sheetDefinedNames.first(where: { $0.key.caseInsensitiveCompare(sheetName) == .orderedSame }),
               let expr = sheetMapEntry.value.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value {
                foundFormula = expr
            }
        }
        if foundFormula == nil, sheetQual == nil {
            foundFormula = options.definedNames.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
        }

        if let expr = foundFormula {
            activeNamedStack.insert(cycleKey)
            let namedCtx = EvaluationContext(sheetIndex: targetSheetIndex, currentAddress: context.currentAddress)
            let value = evaluateFormulaString(expr, context: namedCtx)
            activeNamedStack.remove(cycleKey)
            return value
        }

        // 3. Check if identifier is an entire Table name (`=SUM(Table1)` -> `Table1[#Data]`)
        if sheetQual == nil,
           options.tables.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return resolveStructuredReference(
                StructuredReference(tableName: name, items: [.data], startColumn: nil, endColumn: nil),
                context: context
            )
        }

        return .scalar(.error(.name))
    }

    private func resolveStructuredReference(
        _ sref: StructuredReference,
        context: EvaluationContext
    ) -> FormulaValue {
        let matchedTable: SpreadsheetTable?
        if let tName = sref.tableName {
            matchedTable = options.tables.first { $0.name.caseInsensitiveCompare(tName) == .orderedSame }
        } else if let curAddr = context.currentAddress,
                  context.sheetIndex >= 0 && context.sheetIndex < workbook.sheets.count {
            let curSheetName = workbook.sheets[context.sheetIndex].name
            matchedTable = options.tables.first {
                $0.sheetName.caseInsensitiveCompare(curSheetName) == .orderedSame && $0.range.contains(curAddr)
            }
        } else {
            matchedTable = nil
        }

        guard let table = matchedTable,
              let tableSheetIdx = findSheetIndex(named: table.sheetName) else {
            return .scalar(.error(.ref))
        }

        let norm = table.range.normalized
        let headerRowCount = table.hasHeaderRow ? 1 : 0
        let totalsRowCount = table.hasTotalsRow ? 1 : 0
        let firstDataRow = norm.start.row + headerRowCount
        let lastDataRow = norm.end.row - totalsRowCount

        // Determine horizontal column bounds
        let colStart: Int
        let colEnd: Int
        if let startColName = sref.startColumn {
            guard let c1Offset = table.columnNames.firstIndex(where: { $0.caseInsensitiveCompare(startColName) == .orderedSame }) else {
                return .scalar(.error(.ref))
            }
            let endColName = sref.endColumn ?? startColName
            guard let c2Offset = table.columnNames.firstIndex(where: { $0.caseInsensitiveCompare(endColName) == .orderedSame }) else {
                return .scalar(.error(.ref))
            }
            colStart = norm.start.column + min(c1Offset, c2Offset)
            colEnd = norm.start.column + max(c1Offset, c2Offset)
        } else {
            colStart = norm.start.column
            colEnd = norm.end.column
        }

        // Determine vertical row bounds from ItemSpecifiers
        let items = sref.items.isEmpty ? [.data] : sref.items
        if items.contains(.thisRow) {
            guard let curAddr = context.currentAddress,
                  curAddr.row >= firstDataRow && curAddr.row <= lastDataRow else {
                return .scalar(.error(.value))
            }
            let r = CellRange(
                uncheckedStart: CellAddress(uncheckedRow: curAddr.row, column: colStart),
                end: CellAddress(uncheckedRow: curAddr.row, column: colEnd)
            )
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: tableSheetIdx,
                endSheetIndex: tableSheetIdx,
                rawRange: r
            )))
        }

        var rowMin = Int.max
        var rowMax = Int.min
        for spec in items {
            switch spec {
            case .all:
                rowMin = min(rowMin, norm.start.row)
                rowMax = max(rowMax, norm.end.row)
            case .data:
                guard firstDataRow <= lastDataRow else { return .scalar(.error(.ref)) }
                rowMin = min(rowMin, firstDataRow)
                rowMax = max(rowMax, lastDataRow)
            case .headers:
                guard table.hasHeaderRow else { return .scalar(.error(.ref)) }
                rowMin = min(rowMin, norm.start.row)
                rowMax = max(rowMax, norm.start.row)
            case .totals:
                guard table.hasTotalsRow else { return .scalar(.error(.ref)) }
                rowMin = min(rowMin, norm.end.row)
                rowMax = max(rowMax, norm.end.row)
            case .thisRow:
                break
            }
        }

        guard rowMin <= rowMax else {
            return .scalar(.error(.ref))
        }
        let resolvedRange = CellRange(
            uncheckedStart: CellAddress(uncheckedRow: rowMin, column: colStart),
            end: CellAddress(uncheckedRow: rowMax, column: colEnd)
        )
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: tableSheetIdx,
            endSheetIndex: tableSheetIdx,
            rawRange: resolvedRange
        )))
    }

    private mutating func resolveSpillOperator(on base: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let err)) = base {
            return .scalar(.error(err))
        }
        guard case .reference(let ref) = base,
              ref.areas.count == 1,
              let area = ref.areas.first,
              !area.is3D else {
            return .scalar(.error(.ref))
        }

        let originAddr = area.rawRange.start
        let coord = CellCoordinate(sheetIndex: area.startSheetIndex, address: originAddr)
        if !ensureCellEvaluated(coord) {
            return .scalar(.error(.calc))
        }

        if let cellVal = workbook.sheets[area.startSheetIndex].cells[originAddr]?.value,
           case .error(let code) = cellVal,
           let err = ExcelError(code: code) {
            return .scalar(.error(err))
        }

        if let spilled = spillRanges[coord] {
            return .reference(EvaluatedReference(area: ReferenceArea(
                startSheetIndex: area.startSheetIndex,
                endSheetIndex: area.startSheetIndex,
                rawRange: spilled
            )))
        }

        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: area.startSheetIndex,
            endSheetIndex: area.startSheetIndex,
            rawRange: CellRange(uncheckedStart: originAddr, end: originAddr)
        )))
    }

    // MARK: - Reference Clamping & Cell Reading

    func effectiveRange(for area: ReferenceArea, onSheet sheetIndex: Int) -> CellRange {
        let dims = usedDimensions(forSheet: sheetIndex)
        let norm = area.rawRange.normalized
        let startRow = norm.start.row
        let endRow = area.isFullColumn ? min(norm.end.row, max(startRow, dims.maxRow)) : norm.end.row
        let startCol = norm.start.column
        let endCol = area.isFullRow ? min(norm.end.column, max(startCol, dims.maxColumn)) : norm.end.column
        return CellRange(
            uncheckedStart: CellAddress(uncheckedRow: startRow, column: startCol),
            end: CellAddress(uncheckedRow: endRow, column: endCol)
        )
    }

    mutating func readSingleCell(sheetIndex: Int, address: CellAddress) -> ScalarValue {
        guard sheetIndex >= 0 && sheetIndex < workbook.sheets.count,
              address.row >= 1 && address.row <= CellAddress.maxRow,
              address.column >= 1 && address.column <= CellAddress.maxColumn else {
            return .error(.ref)
        }
        let coord = CellCoordinate(sheetIndex: sheetIndex, address: address)
        if !ensureCellEvaluated(coord) {
            return .error(.calc)
        }
        guard let cell = workbook.sheets[sheetIndex].cells[address] else {
            return .blank
        }
        return ScalarValue(cell.value)
    }

    mutating func valueToMatrix(_ value: FormulaValue) -> [[ScalarValue]] {
        switch value {
        case .omitted:
            return [[.blank]]
        case .scalar(let s):
            return [[s]]
        case .array(let mat):
            return mat.isEmpty ? [[.blank]] : mat
        case .lambda:
            return [[.error(.calc)]]
        case .reference(let ref):
            guard ref.areas.count == 1, let area = ref.areas.first else {
                // Multi-area union cannot coerce directly to a single rectangular array
                return [[.error(.value)]]
            }
            if area.is3D {
                // 3D reference outside aggregate functions evaluates to #VALUE!
                return [[.error(.value)]]
            }
            let clamped = effectiveRange(for: area, onSheet: area.startSheetIndex)
            let rCount = clamped.rowCount
            let cCount = clamped.columnCount
            var matrix: [[ScalarValue]] = []
            matrix.reserveCapacity(rCount)
            for r in clamped.start.row...clamped.end.row {
                var row: [ScalarValue] = []
                row.reserveCapacity(cCount)
                for c in clamped.start.column...clamped.end.column {
                    row.append(readSingleCell(sheetIndex: area.startSheetIndex, address: CellAddress(uncheckedRow: r, column: c)))
                }
                matrix.append(row)
            }
            return matrix
        }
    }

    // Extracts a single ScalarValue, supporting implicit intersection on 1D ranges when needed
    mutating func singleScalar(from value: FormulaValue, context: EvaluationContext? = nil) -> ScalarValue {
        switch value {
        case .omitted:
            return .blank
        case .scalar(let s):
            return s
        case .array(let mat):
            return mat.first?.first ?? .blank
        case .lambda:
            return .error(.calc)
        case .reference(let ref):
            guard ref.areas.count == 1, let area = ref.areas.first, !area.is3D else {
                return .error(.value)
            }
            let norm = area.rawRange.normalized
            if norm.start == norm.end {
                return readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start)
            }
            // Implicit intersection when currentAddress aligns with a single-column or single-row range
            if let cur = context?.currentAddress, area.startSheetIndex == context?.sheetIndex {
                if norm.start.column == norm.end.column && cur.row >= norm.start.row && cur.row <= norm.end.row {
                    return readSingleCell(
                        sheetIndex: area.startSheetIndex,
                        address: CellAddress(uncheckedRow: cur.row, column: norm.start.column)
                    )
                }
                if norm.start.row == norm.end.row && cur.column >= norm.start.column && cur.column <= norm.end.column {
                    return readSingleCell(
                        sheetIndex: area.startSheetIndex,
                        address: CellAddress(uncheckedRow: norm.start.row, column: cur.column)
                    )
                }
            }
            return readSingleCell(sheetIndex: area.startSheetIndex, address: norm.start)
        }
    }

    // MARK: - Type Coercion (Excel Standard Rules)

    func coerceToNumber(_ scalar: ScalarValue) -> Result<Double, ExcelError> {
        switch scalar {
        case .error(let e):
            return .failure(e)
        case .blank:
            return .success(0.0)
        case .number(let n):
            return n.isFinite ? .success(n) : .failure(.num)
        case .boolean(let b):
            return .success(b ? 1.0 : 0.0)
        case .date(let d):
            return .success(ExcelDateConverter.dateToSerial(d, uses1904: workbook.uses1904DateSystem))
        case .text(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.value) }
            if trimmed.hasSuffix("%") {
                let numPart = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
                if let n = Double(numPart), n.isFinite {
                    return .success(n / 100.0)
                }
            }
            // Strip standard currency/grouping if formatted number like "$1,234.56" or "1,234.56"
            if let direct = Double(trimmed), direct.isFinite {
                return .success(direct)
            }
            if let parsed = Self.parseFormattedNumber(trimmed) {
                return .success(parsed)
            }
            if let dateSerial = ExcelDateConverter.parseDateString(trimmed, uses1904: workbook.uses1904DateSystem) {
                return .success(dateSerial)
            }
            if let timeSerial = ExcelDateConverter.parseTimeString(trimmed) {
                return .success(timeSerial)
            }
            return .failure(.value)
        }
    }

    static func parseFormattedNumber(_ trimmed: String) -> Double? {
        var s = trimmed
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("-") {
            negative.toggle()
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else if s.hasPrefix("+") {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("$") || s.hasPrefix("¥") || s.hasPrefix("€") || s.hasPrefix("£") {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        // Validate grouping commas (`1,234,567.89`)
        if s.contains(",") {
            let parts = s.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
            guard let first = groups.first, !first.isEmpty && first.count <= 3,
                  first.allSatisfy({ $0.isNumber }) else {
                return nil
            }
            for g in groups.dropFirst() {
                guard g.count == 3 && g.allSatisfy({ $0.isNumber }) else { return nil }
            }
            s = s.replacingOccurrences(of: ",", with: "")
        }
        guard let val = Double(s), val.isFinite else { return nil }
        return negative ? -val : val
    }

    func coerceToString(_ scalar: ScalarValue) -> Result<String, ExcelError> {
        switch scalar {
        case .error(let e):
            return .failure(e)
        case .blank:
            return .success("")
        case .text(let s):
            return .success(s)
        case .boolean(let b):
            return .success(b ? "TRUE" : "FALSE")
        case .number(let n):
            return n.isFinite ? .success(ExcelTextFormatter.formatGeneralNumber(n)) : .failure(.num)
        case .date(let d):
            let serial = ExcelDateConverter.dateToSerial(d, uses1904: workbook.uses1904DateSystem)
            return .success(ExcelTextFormatter.formatGeneralNumber(serial))
        }
    }

    func coerceToBoolean(_ scalar: ScalarValue) -> Result<Bool, ExcelError> {
        switch scalar {
        case .error(let e):
            return .failure(e)
        case .blank:
            return .success(false)
        case .boolean(let b):
            return .success(b)
        case .number(let n):
            return n.isFinite ? .success(n != 0.0) : .failure(.num)
        case .date(let d):
            return .success(ExcelDateConverter.dateToSerial(d, uses1904: workbook.uses1904DateSystem) != 0.0)
        case .text(let s):
            let upper = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if upper == "TRUE" { return .success(true) }
            if upper == "FALSE" { return .success(false) }
            return .failure(.value)
        }
    }

    // MARK: - Operators & Array Broadcasting

    mutating func liftUnary(
        _ input: FormulaValue,
        transform: (ScalarValue) -> ScalarValue
    ) -> FormulaValue {
        let mat = valueToMatrix(input)
        if mat.count == 1 && mat[0].count == 1 {
            return .scalar(transform(mat[0][0]))
        }
        return .array(mat.map { row in row.map(transform) })
    }

    mutating func liftBinary(
        _ lhs: FormulaValue,
        _ rhs: FormulaValue,
        combine: (ScalarValue, ScalarValue) -> ScalarValue
    ) -> FormulaValue {
        let a = valueToMatrix(lhs)
        let b = valueToMatrix(rhs)
        let aRows = a.count
        let aCols = a[0].count
        let bRows = b.count
        let bCols = b[0].count

        if aRows == 1 && aCols == 1 && bRows == 1 && bCols == 1 {
            return .scalar(combine(a[0][0], b[0][0]))
        }

        let outRows = max(aRows, bRows)
        let outCols = max(aCols, bCols)
        var out: [[ScalarValue]] = []
        out.reserveCapacity(outRows)

        for r in 0..<outRows {
            var row: [ScalarValue] = []
            row.reserveCapacity(outCols)
            for c in 0..<outCols {
                let av: ScalarValue?
                if aRows == 1 && aCols == 1 {
                    av = a[0][0]
                } else if aRows == 1 && c < aCols {
                    av = a[0][c]
                } else if aCols == 1 && r < aRows {
                    av = a[r][0]
                } else if r < aRows && c < aCols {
                    av = a[r][c]
                } else {
                    av = nil
                }

                let bv: ScalarValue?
                if bRows == 1 && bCols == 1 {
                    bv = b[0][0]
                } else if bRows == 1 && c < bCols {
                    bv = b[0][c]
                } else if bCols == 1 && r < bRows {
                    bv = b[r][0]
                } else if r < bRows && c < bCols {
                    bv = b[r][c]
                } else {
                    bv = nil
                }

                if let av, let bv {
                    row.append(combine(av, bv))
                } else {
                    row.append(.error(.na))
                }
            }
            out.append(row)
        }
        return .array(out)
    }

    private mutating func applyUnaryOperator(_ op: FormulaUnaryOperator, to operand: FormulaValue) -> FormulaValue {
        let uses1904 = workbook.uses1904DateSystem
        return liftUnary(operand) { scalar in
            switch Self.staticCoerceNumber(scalar, uses1904: uses1904) {
            case .success(let n):
                let res = (op == .minus) ? -n : n
                return res.isFinite ? .number(res) : .error(.num)
            case .failure(let err):
                return .error(err)
            }
        }
    }

    private mutating func applyBinaryOperator(
        _ op: FormulaBinaryOperator,
        lhs: FormulaValue,
        rhs: FormulaValue
    ) -> FormulaValue {
        switch op {
        case .range:
            return applyRangeOperator(lhs: lhs, rhs: rhs)
        case .intersect:
            return applyIntersectOperator(lhs: lhs, rhs: rhs)
        case .union:
            return applyUnionOperator(lhs: lhs, rhs: rhs)
        case .add, .subtract, .multiply, .divide, .power:
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(lhs, rhs) { a, b in
                switch Self.staticCoerceNumber(a, uses1904: uses1904) {
                case .failure(let e): return .error(e)
                case .success(let na):
                    switch Self.staticCoerceNumber(b, uses1904: uses1904) {
                    case .failure(let e): return .error(e)
                    case .success(let nb):
                        let result: Double
                        switch op {
                        case .add: result = na + nb
                        case .subtract: result = na - nb
                        case .multiply: result = na * nb
                        case .divide:
                            if nb == 0.0 { return .error(.div0) }
                            result = na / nb
                        case .power:
                            if na == 0.0 && nb == 0.0 { return .error(.num) }
                            if na == 0.0 && nb < 0.0 { return .error(.div0) }
                            if na < 0.0 && floor(nb) != nb { return .error(.num) }
                            result = pow(na, nb)
                        default:
                            result = 0.0
                        }
                        return result.isFinite ? .number(result) : .error(.num)
                    }
                }
            }
        case .concat:
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(lhs, rhs) { a, b in
                switch Self.staticCoerceString(a, uses1904: uses1904) {
                case .failure(let e): return .error(e)
                case .success(let sa):
                    switch Self.staticCoerceString(b, uses1904: uses1904) {
                    case .failure(let e): return .error(e)
                    case .success(let sb): return .text(sa + sb)
                    }
                }
            }
        case .equal, .notEqual, .lessThan, .lessOrEqual, .greaterThan, .greaterOrEqual:
            let uses1904 = workbook.uses1904DateSystem
            return liftBinary(lhs, rhs) { a, b in
                Self.compareScalars(a, b, op: op, uses1904: uses1904)
            }
        }
    }

    private func applyRangeOperator(lhs: FormulaValue, rhs: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let e)) = lhs { return .scalar(.error(e)) }
        if case .scalar(.error(let e)) = rhs { return .scalar(.error(e)) }
        guard case .reference(let r1) = lhs,
              case .reference(let r2) = rhs,
              !r1.areas.isEmpty, !r2.areas.isEmpty else {
            return .scalar(.error(.value))
        }
        var minSheet = Int.max
        var maxSheet = Int.min
        var combinedRange = r1.areas[0].rawRange
        var fullCol = true
        var fullRow = true

        for area in r1.areas + r2.areas {
            minSheet = min(minSheet, min(area.startSheetIndex, area.endSheetIndex))
            maxSheet = max(maxSheet, max(area.startSheetIndex, area.endSheetIndex))
            combinedRange = combinedRange.boundingUnion(with: area.rawRange)
            fullCol = fullCol && area.isFullColumn
            fullRow = fullRow && area.isFullRow
        }
        return .reference(EvaluatedReference(area: ReferenceArea(
            startSheetIndex: minSheet,
            endSheetIndex: maxSheet,
            rawRange: combinedRange,
            isFullColumn: fullCol,
            isFullRow: fullRow
        )))
    }

    private func applyIntersectOperator(lhs: FormulaValue, rhs: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let e)) = lhs { return .scalar(.error(e)) }
        if case .scalar(.error(let e)) = rhs { return .scalar(.error(e)) }
        guard case .reference(let r1) = lhs,
              case .reference(let r2) = rhs else {
            return .scalar(.error(.value))
        }

        var intersections: [ReferenceArea] = []
        for a1 in r1.areas {
            for a2 in r2.areas {
                guard !a1.is3D && !a2.is3D && a1.startSheetIndex == a2.startSheetIndex else {
                    continue
                }
                if let overlap = a1.rawRange.intersection(with: a2.rawRange) {
                    intersections.append(ReferenceArea(
                        startSheetIndex: a1.startSheetIndex,
                        endSheetIndex: a1.startSheetIndex,
                        rawRange: overlap,
                        isFullColumn: a1.isFullColumn && a2.isFullColumn,
                        isFullRow: a1.isFullRow && a2.isFullRow
                    ))
                }
            }
        }
        guard !intersections.isEmpty else {
            return .scalar(.error(.null))
        }
        return .reference(EvaluatedReference(areas: intersections))
    }

    private func applyUnionOperator(lhs: FormulaValue, rhs: FormulaValue) -> FormulaValue {
        if case .scalar(.error(let e)) = lhs { return .scalar(.error(e)) }
        if case .scalar(.error(let e)) = rhs { return .scalar(.error(e)) }
        guard case .reference(let r1) = lhs,
              case .reference(let r2) = rhs else {
            return .scalar(.error(.value))
        }
        return .reference(EvaluatedReference(areas: r1.areas + r2.areas))
    }

    // Static helpers for Sendable-clean closures inside liftUnary / liftBinary
    static func staticCoerceNumber(_ scalar: ScalarValue, uses1904: Bool) -> Result<Double, ExcelError> {
        switch scalar {
        case .error(let e): return .failure(e)
        case .blank: return .success(0.0)
        case .number(let n): return n.isFinite ? .success(n) : .failure(.num)
        case .boolean(let b): return .success(b ? 1.0 : 0.0)
        case .date(let d): return .success(ExcelDateConverter.dateToSerial(d, uses1904: uses1904))
        case .text(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.value) }
            if trimmed.hasSuffix("%") {
                let sub = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
                if let n = Double(sub), n.isFinite { return .success(n / 100.0) }
            }
            if let d = Double(trimmed), d.isFinite { return .success(d) }
            if let f = parseFormattedNumber(trimmed) { return .success(f) }
            if let ds = ExcelDateConverter.parseDateString(trimmed, uses1904: uses1904) { return .success(ds) }
            if let ts = ExcelDateConverter.parseTimeString(trimmed) { return .success(ts) }
            return .failure(.value)
        }
    }

    static func staticCoerceString(_ scalar: ScalarValue, uses1904: Bool) -> Result<String, ExcelError> {
        switch scalar {
        case .error(let e): return .failure(e)
        case .blank: return .success("")
        case .text(let s): return .success(s)
        case .boolean(let b): return .success(b ? "TRUE" : "FALSE")
        case .number(let n): return n.isFinite ? .success(ExcelTextFormatter.formatGeneralNumber(n)) : .failure(.num)
        case .date(let d):
            let serial = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            return .success(ExcelTextFormatter.formatGeneralNumber(serial))
        }
    }

    // Excel Cross-Type Comparison Order: Number/Date (rank 1) < Text (rank 2) < Boolean (rank 3)
    // Blank coerces to the counterpart's zero-equivalent (`0.0`, `""`, `false`)
    static func compareScalars(
        _ lhs: ScalarValue,
        _ rhs: ScalarValue,
        op: FormulaBinaryOperator,
        uses1904: Bool
    ) -> ScalarValue {
        if case .error(let e) = lhs { return .error(e) }
        if case .error(let e) = rhs { return .error(e) }

        let ord = excelScalarOrdering(lhs, rhs, uses1904: uses1904)
        let result: Bool
        switch op {
        case .equal: result = (ord == .orderedSame)
        case .notEqual: result = (ord != .orderedSame)
        case .lessThan: result = (ord == .orderedAscending)
        case .lessOrEqual: result = (ord == .orderedAscending || ord == .orderedSame)
        case .greaterThan: result = (ord == .orderedDescending)
        case .greaterOrEqual: result = (ord == .orderedDescending || ord == .orderedSame)
        default: result = false
        }
        return .boolean(result)
    }

    static func excelScalarOrdering(_ rawA: ScalarValue, _ rawB: ScalarValue, uses1904: Bool) -> ComparisonResult {
        if rawA == .blank && rawB == .blank { return .orderedSame }

        let a: ScalarValue
        let b: ScalarValue
        if rawA == .blank {
            switch rawB {
            case .number, .date: a = .number(0.0); b = rawB
            case .text: a = .text(""); b = rawB
            case .boolean: a = .boolean(false); b = rawB
            default: a = .number(0.0); b = rawB
            }
        } else if rawB == .blank {
            switch rawA {
            case .number, .date: a = rawA; b = .number(0.0)
            case .text: a = rawA; b = .text("")
            case .boolean: a = rawA; b = .boolean(false)
            default: a = rawA; b = .number(0.0)
            }
        } else {
            a = rawA
            b = rawB
        }

        func rank(_ s: ScalarValue) -> Int {
            switch s {
            case .number, .date, .blank: return 1
            case .text: return 2
            case .boolean: return 3
            case .error: return 4
            }
        }

        let rA = rank(a)
        let rB = rank(b)
        if rA != rB {
            return rA < rB ? .orderedAscending : .orderedDescending
        }

        switch (a, b) {
        case (.number(let na), .number(let nb)):
            return compareDoublesExcel(na, nb)
        case (.date(let da), .date(let db)):
            return compareDoublesExcel(
                ExcelDateConverter.dateToSerial(da, uses1904: uses1904),
                ExcelDateConverter.dateToSerial(db, uses1904: uses1904)
            )
        case (.number(let na), .date(let db)):
            return compareDoublesExcel(na, ExcelDateConverter.dateToSerial(db, uses1904: uses1904))
        case (.date(let da), .number(let nb)):
            return compareDoublesExcel(ExcelDateConverter.dateToSerial(da, uses1904: uses1904), nb)
        case (.text(let sa), .text(let sb)):
            return sa.lowercased().compare(sb.lowercased())
        case (.boolean(let ba), .boolean(let bb)):
            if ba == bb { return .orderedSame }
            return (!ba && bb) ? .orderedAscending : .orderedDescending
        default:
            return .orderedSame
        }
    }

    private static func compareDoublesExcel(_ a: Double, _ b: Double) -> ComparisonResult {
        let diff = a - b
        if abs(diff) <= 1e-12 * max(1.0, max(abs(a), abs(b))) {
            return .orderedSame
        }
        return a < b ? .orderedAscending : .orderedDescending
    }
}
