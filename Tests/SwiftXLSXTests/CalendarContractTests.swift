import Testing
@testable import SwiftXLSX

@Suite struct CalendarContractTests {
    @Test func epochAndEraBoundaries() throws {
        let cases = [
            (0, 1900, 1, 0), (59, 1900, 2, 28), (60, 1900, 2, 29), (61, 1900, 3, 1), (91, 1900, 3, 31),
            (36_525, 1999, 12, 31), (36_585, 2000, 2, 29), (36_586, 2000, 3, 1),
            (45_292, 2024, 1, 1), (2_958_465, 9999, 12, 31)
        ]
        for (n, y, m, d) in cases {
            for epoch in [false, true] where !epoch || n >= 1462 {
                let serial = epoch ? n - 1462 : n
                let date = try FixedIncomeDayCount.civilFromSerial(serial, uses1904: epoch)
                #expect([date.year, date.month, date.day] == [y, m, d])
                #expect(try FixedIncomeDayCount.serialFromCivil(year: y, month: m, day: d, uses1904: epoch) == serial)
            }
        }
        #expect(FixedIncomeDayCount.daysInMonth(year: 2100, month: 2) == 28)
        #expect(FixedIncomeDayCount.daysInMonth(year: 2000, month: 1) == 31)
    }

    @Test func thirtyDayMonths() throws {
        // US DAYS360 adjusts the end of February, European DAYS360 only adjusts the 31st.
        for (a, b, us, european) in [(44985, 45016, 30, 32), (44957, 45382, 420, 420)] {
            #expect(try FixedIncomeDayCount.days360(startSerial: a, endSerial: b, european: false, uses1904: false) == us)
            #expect(try FixedIncomeDayCount.days360(startSerial: a, endSerial: b, european: true, uses1904: false) == european)
        }
        #expect(try FixedIncomeDayCount.days360NASD(startSerial: 44985, endSerial: 45351, uses1904: false) == 360)
        #expect(try FixedIncomeDayCount.days360NASD(startSerial: 44957, endSerial: 45016, uses1904: false) == 60)
        #expect(try FixedIncomeDayCount.yearFrac(startSerial: 44957, endSerial: 45016, basis: 4, uses1904: false) == 60.0 / 360)
        // A 31st at the end counts as the 30th only if the start is the 30th or 31st. 31 January to 30 March, 15 to 31 January.
        for (start, end, days) in [(44957, 45015, 60), (44941, 44957, 16), (44941, 44941, 0)] {
            #expect(try FixedIncomeDayCount.days360NASD(startSerial: start, endSerial: end, uses1904: false) == days)
            let fraction = try FixedIncomeDayCount.yearFrac(startSerial: start, endSerial: end, basis: 0, uses1904: false)
            #expect(fraction == Double(days) / 360)
        }
    }

    @Test func actualActualDenominator() throws {
        let cases = [
            (44927, 44985, 365.0), (45292, 45352, 366.0), (44986, 45351, 366.0), (44562, 45658, 1461.0 / 4),
            // Up to a year that starts after 29 February 2024, and one that ends after it.
            (45352, 45716, 365.0), (45078, 45366, 366.0)
        ]
        for (start, end, denominator) in cases {
            let value = try FixedIncomeDayCount.yearFrac(startSerial: start, endSerial: end, basis: 1, uses1904: false)
            #expect(value == Double(end - start) / denominator)
        }
    }

    @Test func quarterlyCoupons() throws {
        for basis in 0...4 {
            let schedule = try FixedIncomeDayCount.couponSchedule(
                settlement: 45351, maturity: 45658, frequency: 4, basis: basis, uses1904: false
            )
            #expect(schedule.count == 4)
            #expect(schedule.pcdSerial == 45292 && schedule.ncdSerial == 45383)
            #expect(schedule.daysInPeriod == [90, 91, 90, 91.25, 90][basis])
            #expect(schedule.daysBS == (basis == 0 || basis == 4 ? 58.0 : 59.0))
            #expect(schedule.daysNC == 32)
        }
        let first = try FixedIncomeDayCount.couponSchedule(
            settlement: 0, maturity: 91, frequency: 4, basis: 1, uses1904: true
        )
        #expect(first.pcdSerial == 0 && first.daysBS == 0)
        let yearly = try FixedIncomeDayCount.couponSchedule(
            settlement: 45352, maturity: 46023, frequency: 1, basis: 1, uses1904: false
        )
        #expect([yearly.count, yearly.pcdSerial, yearly.ncdSerial] == [2, 45292, 45658])
        let longest = try FixedIncomeDayCount.couponSchedule(
            settlement: 45292, maturity: 264437, frequency: 4, basis: 1, uses1904: false
        )
        #expect(longest.count == 2400)
    }
}
