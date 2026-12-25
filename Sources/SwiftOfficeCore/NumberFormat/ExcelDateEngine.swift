import Foundation

// MARK: - Hinnant Civil Date, Lotus 1900 Bug and Japanese Era Engine

private struct JapaneseEra: Sendable, Equatable {
    let latinInitial: String
    let shortKanji: String
    let fullKanji: String
    let startYear: Int
    let startMonth: Int
    let startDay: Int

    func contains(year: Int, month: Int, day: Int) -> Bool {
        if year != startYear { return year > startYear }
        if month != startMonth { return month > startMonth }
        return day >= startDay
    }
}

private struct ExcelCalendarDate: Sendable, Equatable {
    let year: Int
    let month: Int
    let day: Int
    let weekdayIndex: Int
    let hour24: Int
    let minute: Int
    let second: Int
    let fractionalTicks: Int
    let fractionalScale: Int
    let totalTicks: Int64
}

extension SpreadsheetFormat {
    private static let japaneseEras: [JapaneseEra] = [
        JapaneseEra(latinInitial: "R", shortKanji: "令", fullKanji: "令和", startYear: 2019, startMonth: 5, startDay: 1),
        JapaneseEra(latinInitial: "H", shortKanji: "平", fullKanji: "平成", startYear: 1989, startMonth: 1, startDay: 8),
        JapaneseEra(latinInitial: "S", shortKanji: "昭", fullKanji: "昭和", startYear: 1926, startMonth: 12, startDay: 25),
        JapaneseEra(latinInitial: "T", shortKanji: "大", fullKanji: "大正", startYear: 1912, startMonth: 7, startDay: 30),
        JapaneseEra(latinInitial: "M", shortKanji: "明", fullKanji: "明治", startYear: 1868, startMonth: 9, startDay: 8)
    ]

    static let shortMonthNames = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]
    static let fullMonthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December"
    ]
    private static let narrowMonthNames = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
    private static let shortWeekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let fullWeekdayNames = [
        "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"
    ]
    private static let shortJapaneseWeekdays = ["日", "月", "火", "水", "木", "金", "土"]
    private static let fullJapaneseWeekdays = [
        "日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"
    ]

    private static func resolveJapaneseEra(year: Int, month: Int, day: Int) -> (era: JapaneseEra, eraYear: Int)? {
        for era in japaneseEras where era.contains(year: year, month: day == 0 ? 1 : month, day: max(1, day)) {
            return (era, year - era.startYear + 1)
        }
        return nil
    }

    private static func decodeExcelSerial(
        _ serial: Double,
        fractionalSecondDigits: Int,
        epoch1904: Bool
    ) -> ExcelCalendarDate? {
        guard serial >= 0.0, serial.isFinite else { return nil }

        var scale = 1
        for _ in 0..<max(0, min(fractionalSecondDigits, 9)) { scale *= 10 }
        let ticksPerSecond = Int64(scale)
        let ticksPerDay = Int64(86_400) * ticksPerSecond

        let wholeDaysFloor = serial.rounded(.down)
        guard wholeDaysFloor < Double(Int64.max / ticksPerDay) else { return nil }
        let wholeDays = Int64(wholeDaysFloor)
        let dayFraction: Double = max(0.0, serial - wholeDaysFloor)
        let roundedDayTicks: Double = (dayFraction * Double(ticksPerDay) + 0.5 + 1e-9).rounded(.down)
        let dayTicks = Int64(roundedDayTicks)
        let carryDays = dayTicks / ticksPerDay
        let remTicks = dayTicks % ticksPerDay
        let totalTicks = wholeDays * ticksPerDay + dayTicks
        // The calendar adds less than a million days, which must fit a 32-bit `Int` as well.
        guard let daySerial = Int(exactly: wholeDays + carryDays), daySerial < Int.max - 1_000_000 else { return nil }

        let totalSecondsInDay = Int(remTicks / ticksPerSecond)
        let fractionalTicks = Int(remTicks % ticksPerSecond)
        let hour24 = totalSecondsInDay / 3600
        let minute = (totalSecondsInDay % 3600) / 60
        let second = totalSecondsInDay % 60

        let year: Int, month: Int, day: Int, weekdayIndex: Int
        if epoch1904 {
            let eff = daySerial + 1462
            (year, month, day) = civilFromExcel1899Dec30Offset(eff)
            weekdayIndex = ((eff % 7) + 6) % 7
        } else {
            if daySerial == 0 {
                year = 1900; month = 1; day = 0; weekdayIndex = 6
            } else if daySerial < 60 {
                if daySerial <= 31 {
                    year = 1900; month = 1; day = daySerial
                } else {
                    year = 1900; month = 2; day = daySerial - 31
                }
                weekdayIndex = ((daySerial % 7) + 6) % 7
            } else if daySerial == 60 {
                year = 1900; month = 2; day = 29; weekdayIndex = 3
            } else {
                (year, month, day) = civilFromExcel1899Dec30Offset(daySerial)
                weekdayIndex = ((daySerial % 7) + 6) % 7
            }
        }
        return ExcelCalendarDate(
            year: year, month: month, day: day, weekdayIndex: weekdayIndex,
            hour24: hour24, minute: minute, second: second,
            fractionalTicks: fractionalTicks, fractionalScale: scale, totalTicks: totalTicks
        )
    }

    /// Howard Hinnant's O(1) proleptic Gregorian `civil_from_days`, anchored at `1899-12-30` (`offset == 0`).
    package static func civilFromExcel1899Dec30Offset(_ daysSince1899Dec30: Int) -> (year: Int, month: Int, day: Int) {
        let z = daysSince1899Dec30 - 25_569 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        return (y + (m <= 2 ? 1 : 0), m, d)
    }

    /// Howard Hinnant's O(1) `days_from_civil`, returning days relative to `1970-01-01` (`0`).
    package static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func renderDateTimeSection(
        serial: Double,
        tokens: [DateToken],
        is12Hour: Bool,
        fractionalSecondDigits: Int,
        epoch1904: Bool,
        useGannen: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        guard let dt = decodeExcelSerial(
            serial,
            fractionalSecondDigits: fractionalSecondDigits,
            epoch1904: epoch1904
        ) else {
            return "#####"
        }
        let eraInfo = resolveJapaneseEra(year: dt.year, month: dt.month, day: max(1, dt.day))
        let ticksPerSecond = Int64(dt.fractionalScale)
        var out = FillCollector()

        let hasFullEraName = tokens.contains {
            if case .eraName(let c) = $0 { return c >= 3 }
            return false
        }
        for token in tokens {
            switch token {
            case .literal(let s):
                out.append(s)
            case .padding:
                out.append(" ")
            case .repeatFill(let ch):
                out.setFill(ch)
            default:
                if let text = formatCalendarToken(
                    token,
                    dt: dt,
                    eraInfo: eraInfo,
                    useGannen: useGannen,
                    hasFullEraName: hasFullEraName,
                    transliteration: transliteration
                ) {
                    out.append(text)
                } else if let text = formatClockTimeToken(
                    token,
                    dt: dt,
                    is12Hour: is12Hour,
                    fractionalSecondDigits: fractionalSecondDigits,
                    ticksPerSecond: ticksPerSecond
                ) {
                    out.append(text)
                }
            }
        }
        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }

    private static func formatCalendarToken(
        _ token: DateToken,
        dt: ExcelCalendarDate,
        eraInfo: (era: JapaneseEra, eraYear: Int)?,
        useGannen: Bool,
        hasFullEraName: Bool,
        transliteration: NumeralTransliteration?
    ) -> String? {
        let positionalKanji = (transliteration == .dbNum1 || transliteration == .dbNum2)
        switch token {
        case .year(let count):
            return count <= 2 ? zeroPad(dt.year % 100, minDigits: 2) : zeroPad(dt.year, minDigits: 4)
        case .month(let count):
            if positionalKanji, count <= 2, let tr = transliteration {
                return tr.formatPositionalInteger(Int64(dt.month))
            }
            return formatMonthToken(count: count, month: dt.month)
        case .day(let count):
            if positionalKanji, count <= 2, let tr = transliteration {
                return tr.formatPositionalInteger(Int64(dt.day))
            }
            return formatDayToken(count: count, day: dt.day, weekdayIndex: dt.weekdayIndex)
        case .japaneseWeekday(let count):
            return count <= 3 ? shortJapaneseWeekdays[dt.weekdayIndex] : fullJapaneseWeekdays[dt.weekdayIndex]
        case .eraName(let count):
            return formatEraNameToken(count: count, eraInfo: eraInfo)
        case .eraYear(let count):
            return formatEraYearToken(
                count: count,
                year: dt.year,
                eraInfo: eraInfo,
                useGannen: useGannen,
                hasFullEraName: hasFullEraName,
                transliteration: positionalKanji ? transliteration : nil
            )
        default:
            return nil
        }
    }

    private static func formatMonthToken(count: Int, month: Int) -> String {
        let mIndex = max(0, min(11, month - 1))
        switch count {
        case 1: return String(month)
        case 2: return zeroPad(month, minDigits: 2)
        case 3: return shortMonthNames[mIndex]
        case 4: return fullMonthNames[mIndex]
        default: return narrowMonthNames[mIndex]
        }
    }

    private static func formatDayToken(count: Int, day: Int, weekdayIndex: Int) -> String {
        switch count {
        case 1: return String(day)
        case 2: return zeroPad(day, minDigits: 2)
        case 3: return shortWeekdayNames[weekdayIndex]
        default: return fullWeekdayNames[weekdayIndex]
        }
    }

    private static func formatEraNameToken(count: Int, eraInfo: (era: JapaneseEra, eraYear: Int)?) -> String {
        guard let (era, _) = eraInfo else { return "" }
        switch count {
        case 1: return era.latinInitial
        case 2: return era.shortKanji
        default: return era.fullKanji
        }
    }

    private static func formatEraYearToken(
        count: Int,
        year: Int,
        eraInfo: (era: JapaneseEra, eraYear: Int)?,
        useGannen: Bool,
        hasFullEraName: Bool,
        transliteration: NumeralTransliteration?
    ) -> String {
        guard let (_, eraYear) = eraInfo else {
            return count == 1 ? String(year) : zeroPad(year, minDigits: 4)
        }
        if (useGannen || (hasFullEraName && count == 1)) && eraYear == 1 {
            return "元"
        }
        if let tr = transliteration {
            return tr.formatPositionalInteger(Int64(eraYear))
        }
        return count == 1 ? String(eraYear) : zeroPad(eraYear, minDigits: 2)
    }

    private static func formatClockTimeToken(
        _ token: DateToken,
        dt: ExcelCalendarDate,
        is12Hour: Bool,
        fractionalSecondDigits: Int,
        ticksPerSecond: Int64
    ) -> String? {
        switch token {
        case .hour(let count):
            let mod12 = dt.hour24 % 12
            let displayHour = is12Hour ? (mod12 == 0 ? 12 : mod12) : dt.hour24
            return count == 1 ? String(displayHour) : zeroPad(displayHour, minDigits: 2)
        case .minute(let count):
            return count == 1 ? String(dt.minute) : zeroPad(dt.minute, minDigits: 2)
        case .second(let count):
            return count == 1 ? String(dt.second) : zeroPad(dt.second, minDigits: 2)
        case .fractionalSecond(let digits):
            return formatFractionalSecondToken(
                digits: digits,
                fractionalTicks: dt.fractionalTicks,
                fractionalSecondDigits: fractionalSecondDigits
            )
        case .elapsedHours(let width):
            return zeroPad64(dt.totalTicks / (Int64(3600) * ticksPerSecond), minDigits: width)
        case .elapsedMinutes(let width):
            return zeroPad64(dt.totalTicks / (Int64(60) * ticksPerSecond), minDigits: width)
        case .elapsedSeconds(let width):
            return zeroPad64(dt.totalTicks / ticksPerSecond, minDigits: width)
        case .amPm(let amText, let pmText):
            return dt.hour24 < 12 ? amText : pmText
        default:
            return nil
        }
    }

    private static func formatFractionalSecondToken(
        digits: Int,
        fractionalTicks: Int,
        fractionalSecondDigits: Int
    ) -> String {
        var divisor = 1
        if fractionalSecondDigits > digits {
            for _ in 0..<(fractionalSecondDigits - digits) { divisor *= 10 }
        }
        return "." + zeroPad(fractionalTicks / divisor, minDigits: digits)
    }
}

// MARK: - Dates and Serial Numbers

package enum ExcelDateEngine {
    package struct DateTimeParts: Equatable, Sendable {
        package let year: Int
        package let month: Int
        package let day: Int
        package let hour: Int
        package let minute: Int
        package let second: Int

        package init(
            year: Int,
            month: Int,
            day: Int,
            hour: Int = 0,
            minute: Int = 0,
            second: Int = 0
        ) {
            self.year = year
            self.month = month
            self.day = day
            self.hour = hour
            self.minute = minute
            self.second = second
        }
    }

    private static let secondsPerDay: Double = 86_400.0
    private static let epoch1900ZeroTimestamp: TimeInterval = -2_209_075_200.0 // 1899-12-31 00:00:00 UTC
    private static let epoch1904ZeroTimestamp: TimeInterval = -2_082_844_800.0 // 1904-01-01 00:00:00 UTC

    package static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }

    package static func dateToSerial(_ date: Date, uses1904: Bool) -> Double {
        let ts = date.timeIntervalSince1970
        if uses1904 {
            return (ts - epoch1904ZeroTimestamp) / secondsPerDay
        }
        let rawDays = (ts - epoch1900ZeroTimestamp) / secondsPerDay
        return rawDays >= 60.0 ? (rawDays + 1.0) : rawDays
    }

    package static func serialToDate(_ serial: Double, uses1904: Bool) -> Date? {
        guard serial.isFinite, serial >= 0 else { return nil }
        if uses1904 {
            return Date(timeIntervalSince1970: epoch1904ZeroTimestamp + serial * secondsPerDay)
        }
        let adjusted = serial >= 61.0 ? (serial - 1.0) : (serial >= 60.0 ? 59.0 + (serial - 60.0) : serial)
        return Date(timeIntervalSince1970: epoch1900ZeroTimestamp + adjusted * secondsPerDay)
    }

    /// Exact O(1) Excel `DATE(year, month, day)` supporting 1900 fictional leap day rollover.
    package static func makeSerial<E: Error>(
        year: Int,
        month: Int,
        day: Int,
        uses1904: Bool,
        numError: E
    ) -> Result<Double, E> {
        var y = year
        if y >= 0 && y < 1900 { y += 1900 }
        guard y >= 1900 && y <= 9999 else { return .failure(numError) }

        let totalMonths = y * 12 + (month - 1)
        let normYear = totalMonths >= 0 ? (totalMonths / 12) : ((totalMonths - 11) / 12)
        let normMonth = totalMonths - normYear * 12 + 1
        guard normYear >= 1899 && normYear <= 9999 else { return .failure(numError) }

        if uses1904 {
            let firstOfMonth = SpreadsheetFormat.daysSince1970(year: normYear, month: normMonth, day: 1) + 24_107
            let serial = firstOfMonth + (day - 1)
            guard serial >= 0, normYear < 9999 || serial <= 2_957_003 else { return .failure(numError) }
            return .success(Double(serial))
        } else {
            let gDays1st = SpreadsheetFormat.daysSince1970(year: normYear, month: normMonth, day: 1) + 25_568
            let serial: Int
            if normYear < 1900 || (normYear == 1900 && normMonth <= 2) {
                serial = gDays1st + (day - 1)
            } else {
                serial = (gDays1st + 1) + (day - 1)
            }
            guard serial >= 0 && serial <= 2_958_465 else { return .failure(numError) }
            return .success(Double(serial))
        }
    }

    package static func components<E: Error>(
        fromSerial serial: Double,
        uses1904: Bool,
        numError: E
    ) -> Result<DateTimeParts, E> {
        guard serial.isFinite, serial >= 0, serial < 2_958_466 else { return .failure(numError) }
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

        if uses1904 {
            let (y, m, d) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(wholeDays + 1462)
            return .success(DateTimeParts(year: y, month: m, day: d, hour: hour, minute: minute, second: second))
        } else {
            if wholeDays == 0 {
                return .success(DateTimeParts(year: 1900, month: 1, day: 0, hour: hour, minute: minute, second: second))
            }
            if wholeDays == 60 {
                return .success(DateTimeParts(year: 1900, month: 2, day: 29, hour: hour, minute: minute, second: second))
            }
            if wholeDays < 60 {
                let m = wholeDays <= 31 ? 1 : 2
                let d = wholeDays <= 31 ? wholeDays : (wholeDays - 31)
                return .success(
                    DateTimeParts(year: 1900, month: m, day: d, hour: hour, minute: minute, second: second)
                )
            }
            let (y, m, d) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(wholeDays)
            return .success(DateTimeParts(year: y, month: m, day: d, hour: hour, minute: minute, second: second))
        }
    }

    /// Fast pure-Swift ISO-8601 parser for SpreadsheetML `t="d"` cells.
    package static func parseISO8601Date(_ text: String) -> Date? {
        var copy = text
        return copy.withUTF8 { buf in
            var i = 0
            var end = buf.count
            while i < end && (buf[i] == 32 || buf[i] == 9 || buf[i] == 10 || buf[i] == 13) { i += 1 }
            while end > i && (buf[end - 1] == 32 || buf[end - 1] == 9 || buf[end - 1] == 10 || buf[end - 1] == 13) {
                end -= 1
            }
            guard end - i >= 10 else { return nil }

            func readDigits(_ count: Int) -> Int? {
                guard i + count <= end else { return nil }
                var val = 0
                for _ in 0..<count {
                    let b = buf[i]
                    guard b >= 48 && b <= 57 else { return nil }
                    val = val * 10 + Int(b - 48)
                    i += 1
                }
                return val
            }

            guard let year = readDigits(4), i < end, buf[i] == 45 else { return nil }
            i += 1
            guard let month = readDigits(2), (1...12).contains(month), i < end, buf[i] == 45 else { return nil }
            i += 1
            guard let day = readDigits(2),
                  (1...Self.daysInCivilMonth(year: year, month: month)).contains(day) else { return nil }

            let days = SpreadsheetFormat.daysSince1970(year: year, month: month, day: day)
            if i == end {
                return Date(timeIntervalSince1970: Double(days) * secondsPerDay)
            }
            guard buf[i] == 84 || buf[i] == 116 || buf[i] == 32 else { return nil }
            i += 1
            guard let hour = readDigits(2), (0...23).contains(hour), i < end, buf[i] == 58 else { return nil }
            i += 1
            guard let minute = readDigits(2), (0...59).contains(minute) else { return nil }

            var second = 0
            var fracSeconds = 0.0
            if i < end && buf[i] == 58 {
                i += 1
                guard let sec = readDigits(2), (0...60).contains(sec) else { return nil }
                second = min(59, sec)
                if i < end && buf[i] == 46 {
                    i += 1
                    var scale = 0.1
                    var sawDigit = false
                    while i < end && buf[i] >= 48 && buf[i] <= 57 {
                        sawDigit = true
                        fracSeconds += Double(buf[i] - 48) * scale
                        scale *= 0.1
                        i += 1
                    }
                    guard sawDigit else { return nil }
                }
            }

            var tzOffsetSeconds = 0
            if i < end {
                let tz = buf[i]
                if tz == 90 || tz == 122 {
                    i += 1
                } else if tz == 43 || tz == 45 {
                    let sign = (tz == 43) ? 1 : -1
                    i += 1
                    guard let tzH = readDigits(2), (0...23).contains(tzH) else { return nil }
                    var tzM = 0
                    if i < end {
                        if buf[i] == 58 { i += 1 }
                        guard let m = readDigits(2), (0...59).contains(m) else { return nil }
                        tzM = m
                    }
                    tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
                } else {
                    return nil
                }
            }
            guard i == end else { return nil }
            let total = Double(days) * secondsPerDay
                + Double(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
                + fracSeconds
            return Date(timeIntervalSince1970: total)
        }
    }

    package static func formatISO8601UTC(_ date: Date) -> String {
        // The years 1 to 9999, like `formatW3CDTF`. This order of the arguments also replaces NaN.
        let seconds = min(253_402_300_799, max(-62_135_596_800, date.timeIntervalSince1970))
        let whole = floor(seconds)
        let micros = Int(((seconds - whole) * 1_000_000).rounded())
        let totalSecs = Int64(whole) + Int64(micros / 1_000_000)
        let dayOffset = Int(totalSecs >= 0 ? (totalSecs / 86_400) : ((totalSecs - 86_399) / 86_400))
        let secInDay = Int(totalSecs - Int64(dayOffset) * 86_400)
        let (y, m, d) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(dayOffset + 25_569)
        let hr = secInDay / 3600
        let mn = (secInDay % 3600) / 60
        let sc = secInDay % 60
        let yStr = SpreadsheetFormat.zeroPad(y, minDigits: 4)
        let mStr = SpreadsheetFormat.zeroPad(m, minDigits: 2)
        let dStr = SpreadsheetFormat.zeroPad(d, minDigits: 2)
        let datePart = "\(yStr)-\(mStr)-\(dStr)"
        var fraction = ""
        if micros % 1_000_000 != 0 {
            fraction = "." + SpreadsheetFormat.zeroPad(micros, minDigits: 6)
            while fraction.last == "0" { fraction.removeLast() }
        }
        let hStr = SpreadsheetFormat.zeroPad(hr, minDigits: 2)
        let minStr = SpreadsheetFormat.zeroPad(mn, minDigits: 2)
        let sStr = SpreadsheetFormat.zeroPad(sc, minDigits: 2)
        return "\(datePart)T\(hStr):\(minStr):\(sStr)\(fraction)Z"
    }

    private static func daysInCivilMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28
        default: return 30
        }
    }

    private static func monthIndexFromName(_ raw: String) -> Int? {
        let lower = raw.lowercased()
        for (idx, name) in SpreadsheetFormat.shortMonthNames.enumerated() where name.lowercased() == lower {
            return idx + 1
        }
        for (idx, name) in SpreadsheetFormat.fullMonthNames.enumerated() where name.lowercased() == lower {
            return idx + 1
        }
        return nil
    }

    package static func parseDateString(_ text: String, uses1904: Bool, defaultYear: Int? = nil) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let datePart: String
        var timeFraction = 0.0
        if let tSep = trimmed.firstIndex(where: { $0 == "T" || $0 == "t" }),
           trimmed.distance(from: trimmed.startIndex, to: tSep) >= 8 {
            datePart = String(trimmed[..<tSep])
            let timeStr = String(trimmed[trimmed.index(after: tSep)...])
            guard let tf = parsePureTimeTokens(timeStr) else { return nil }
            timeFraction = tf
        } else if let spaceIdx = trimmed.firstIndex(of: " "),
                  trimmed[trimmed.index(after: spaceIdx)...].contains(":") {
            datePart = String(trimmed[..<spaceIdx]).trimmingCharacters(in: .whitespaces)
            let timeStr = String(trimmed[trimmed.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespaces)
            guard let tf = parsePureTimeTokens(timeStr) else { return nil }
            timeFraction = tf
        } else {
            datePart = trimmed
        }

        guard let (y, m, d) = parseDateOnlyTokens(datePart, defaultYear: defaultYear) else { return nil }
        if !uses1904 && y == 1900 && m == 2 && d == 29 {
            return 60.0 + timeFraction
        }
        guard (1...daysInCivilMonth(year: y, month: m)).contains(d) else { return nil }
        struct DummyErr: Error {}
        guard case .success(let baseSerial) = makeSerial(
            year: y,
            month: m,
            day: d,
            uses1904: uses1904,
            numError: DummyErr()
        ) else {
            return nil
        }
        return baseSerial + timeFraction
    }

    private static func parseDateOnlyTokens(_ s: String, defaultYear: Int? = nil) -> (Int, Int, Int)? {
        if let year = defaultYear, s.contains("/") || s.contains("-") {
            let parts = s.split(separator: s.contains("/") ? "/" : "-", omittingEmptySubsequences: false)
            if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) {
                if parts[0].count == 4, (1900...9999).contains(a), (1...12).contains(b) { return (a, b, 1) }
                if (1...12).contains(a) { return (year, a, b) }
                if (13...31).contains(a), (1...12).contains(b) { return (year, b, a) }
            }
        }
        if (s.contains("-") || s.contains(" ")) && !s.contains(",") {
            let separator: Character = s.contains("-") ? "-" : " "
            let parts = s.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2, let y = defaultYear, let m = monthIndexFromName(parts[0]), let d = Int(parts[1]) {
                return (y, m, d)
            }
            guard parts.count == 3 else { return nil }
            if let y = Int(parts[0]), parts[0].count == 4, let m = Int(parts[1]) ?? monthIndexFromName(parts[1]), let d = Int(parts[2]),
               (1...12).contains(m) {
                return (y, m, d)
            }
            if let d = Int(parts[0]), let m = monthIndexFromName(parts[1]), let y = Int(parts[2]) {
                let fullY = (y >= 0 && y < 100) ? (y < 30 ? 2000 + y : 1900 + y) : y
                return (fullY, m, d)
            }
            return nil
        }
        if s.contains("/") {
            let parts = s.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3,
                  let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]) else { return nil }
            if parts[0].count == 4 {
                guard (1...12).contains(b) else { return nil }
                return (a, b, c)
            }
            let fullY = (c >= 0 && c < 100) ? (c < 30 ? 2000 + c : 1900 + c) : c
            guard (1...12).contains(a) else { return nil }
            return (fullY, a, b)
        }
        if let commaIdx = s.firstIndex(of: ",") {
            let left = s[..<commaIdx].trimmingCharacters(in: .whitespaces)
            let right = s[s.index(after: commaIdx)...].trimmingCharacters(in: .whitespaces)
            let leftParts = left.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard leftParts.count == 2,
                  let m = monthIndexFromName(leftParts[0]),
                  let d = Int(leftParts[1]),
                  let y = Int(right) else { return nil }
            return (y, m, d)
        }
        return nil
    }

    package static func parseTimeString(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let spaceIdx = trimmed.firstIndex(of: " "),
           trimmed[trimmed.index(after: spaceIdx)...].contains(":") {
            let dateCandidate = String(trimmed[..<spaceIdx]).trimmingCharacters(in: .whitespaces)
            if parseDateOnlyTokens(dateCandidate) != nil {
                let timePart = String(trimmed[trimmed.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespaces)
                return parsePureTimeTokens(timePart)
            }
        }
        return parsePureTimeTokens(trimmed)
    }

    private static func parsePureTimeTokens(_ raw: String) -> Double? {
        var body = raw.trimmingCharacters(in: .whitespaces)
        var ampm: Int?
        let upper = body.uppercased()
        if upper.hasSuffix("AM") {
            ampm = 0
            body = String(body.dropLast(2)).trimmingCharacters(in: .whitespaces)
        } else if upper.hasSuffix("PM") {
            ampm = 1
            body = String(body.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        if ampm != nil && !body.contains(":") { body += ":00" }
        guard body.contains(":") else { return nil }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3,
              var hr = Int(parts[0]),
              let mn = Int(parts[1]),
              hr >= 0, mn >= 0, mn <= 9999 else { return nil }

        if let ampm {
            guard hr >= 1 && hr <= 12 && mn < 60 else { return nil }
            if ampm == 0 {
                if hr == 12 { hr = 0 }
            } else if hr < 12 {
                hr += 12
            }
        } else {
            guard hr <= 9999 else { return nil }
        }

        var sec = 0.0
        if parts.count == 3 {
            guard let sVal = Double(parts[2]), sVal >= 0, sVal < (ampm == nil ? 10000 : 60) else { return nil }
            sec = sVal
        }
        return (Double(hr * 3600 + mn * 60) + sec) / secondsPerDay
    }
}
