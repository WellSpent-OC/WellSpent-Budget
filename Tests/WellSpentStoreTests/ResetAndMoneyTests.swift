import Testing
import Foundation
import WellSpentModel

@Suite("Budget periods and money")
struct ResetAndMoneyTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    @Test func aWeeklyBudgetRunsFromItsResetDayForSevenDays() {
        // 2027-03-03 is a Wednesday, and 2 is Monday.
        let period = ResetSchedule.weekly(weekday: 2).period(containing: day(2027, 3, 3), calendar: calendar)
        #expect(period == BudgetPeriod(start: day(2027, 3, 1), end: day(2027, 3, 8)))
        #expect(period.contains(day(2027, 3, 7)))
        #expect(!period.contains(day(2027, 3, 8)))
    }

    @Test func aMonthlyBudgetWithNoResetDayNeverResets() {
        let date = day(2027, 3, 3)
        #expect(ResetSchedule.monthly(days: []).period(containing: date, calendar: calendar)
                == ResetSchedule.never.period(containing: date, calendar: calendar))
    }

    @Test func eachCurrencyHasItsSymbol() {
        #expect(Currency.allCases.map(\.symbol) == ["$", "\u{20AC}", "\u{A3}", "$", "$"])
    }

    @Test func moneyAddsUpAndKnowsItsSign() {
        var running = Money.total([Money(minorUnits: 500), Money(minorUnits: -700)])
        #expect(running.isNegative)
        #expect(running.magnitude == Money(minorUnits: 200))
        running += Money(minorUnits: 300)
        running -= Money(minorUnits: 50)
        #expect(running == Money.dollars(0.5))
    }
}
