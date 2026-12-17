import Foundation
import Testing
import WellSpentCrypto
import WellSpentModel

/// The loan record's shape, the contract the server and every app build
/// against (the loans design, 2026-12-09).
@Suite("Loan record")
struct LoanRecordTests {
    private let group = GroupID(UUID())
    private let day = Date(timeIntervalSince1970: 1_796_601_600)

    private func roundTrip(_ loan: Loan) throws -> Loan {
        try JSONDecoder().decode(Loan.self, from: JSONEncoder().encode(loan))
    }

    @Test func aMortgageKeepsEveryFieldThroughSync() throws {
        var loan = Loan(groupID: group, kind: Loan.Kind.mortgage, name: "14 N mortgage",
                        amount: Money(minorUnits: 42_000_000), startDate: day, rateMilliPercent: 6875)
        loan.lender = "First Bank"
        loan.accountLast4 = "0042"
        loan.termMonths = 360
        loan.escrowAmount = Money(minorUnits: 41_250)
        loan.paymentDay = 1
        loan.paymentRepeatID = RecordID(UUID())
        loan.placeLink = RecordID(UUID())
        loan.statements = [.init(date: day, balance: Money(minorUnits: 41_512_345))]
        #expect(try roundTrip(loan) == loan)
        #expect(Loan.recordType.rawValue == "loan")
    }

    @Test func aHelocAndACardKeepTheirOwnFields() throws {
        var heloc = Loan(groupID: group, kind: Loan.Kind.heloc, name: "HELOC", amount: Money(minorUnits: 10_000_000),
                         startDate: day, rateMilliPercent: 8250, rateIsFixed: false)
        heloc.drawPeriodEnd = day.addingTimeInterval(10 * 365 * 86_400)
        heloc.repayMonths = 240
        heloc.draws = [.init(date: day, amount: Money(minorUnits: 2_500_000))]
        heloc.usedAsChecking = true
        #expect(try roundTrip(heloc) == heloc)

        var card = Loan(groupID: group, kind: Loan.Kind.creditCard, name: "Card", amount: Money(minorUnits: 1_500_000),
                        startDate: day, rateMilliPercent: 24_990, rateIsFixed: false)
        card.statementCloseDay = 20
        card.paymentDay = 15
        card.minimumAmount = Money(minorUnits: 3_500)
        card.promoEnd = day.addingTimeInterval(180 * 86_400)
        card.promoRateMilliPercent = 0
        #expect(try roundTrip(card) == card)
    }

    @Test func aKindThisBuildDoesNotKnowIsKept() throws {
        let later = Loan(groupID: group, kind: "studentLoan", name: "Later", amount: Money(minorUnits: 100),
                         startDate: day, rateMilliPercent: 500)
        let read = try roundTrip(later)
        #expect(read.kind == "studentLoan")
        #expect(!read.isKnownKind)
    }

    @Test func theExtraTheRuleAndTheRateChangesKeepThroughSync() throws {
        var heloc = Loan(groupID: group, kind: Loan.Kind.heloc, name: "HELOC", rateMilliPercent: 8250)
        heloc.extraAmount = Money(minorUnits: 20_000)
        heloc.minimumRule = .init(kind: Loan.MinimumRule.percentOfBalance, percentMilli: 1500)
        heloc.rateChanges = [.init(date: day, rateMilliPercent: 7750)]
        heloc.chargesBackInterest = true
        #expect(try roundTrip(heloc) == heloc)
    }

    /// A name and a kind are enough, and no rate is not 0%.
    @Test func aLoanWithNoTermsKeepsThemUnknown() throws {
        let bare = try roundTrip(Loan(groupID: group, kind: Loan.Kind.heloc, name: "HELOC"))
        #expect(bare.amount == nil)
        #expect(bare.startDate == nil)
        #expect(bare.rateMilliPercent == nil)
        #expect(bare.rateChanges.isEmpty)
        #expect(!bare.chargesBackInterest)
        let free = Loan(groupID: group, kind: Loan.Kind.payLater, name: "Sofa", rateMilliPercent: 0)
        #expect(try roundTrip(free).rateMilliPercent == 0)
    }

    /// A loan with only what the first build writes still reads: lists are
    /// empty and switches off.
    @Test func fieldsLeftOutReadAsEmptyAndOff() throws {
        let id = UUID().uuidString, groupID = UUID().uuidString
        let json = """
        {"id":"\(id)","groupID":"\(groupID)","kind":"carLoan","name":"Car",
         "amount":{"minorUnits":2500000,"currency":"USD"},"startDate":0,"rateMilliPercent":4900,
         "createdAt":0,"updatedAt":0}
        """
        let loan = try JSONDecoder().decode(Loan.self, from: Data(json.utf8))
        #expect(loan.statements.isEmpty)
        #expect(loan.draws.isEmpty)
        #expect(loan.usedAsChecking == false)
        #expect(loan.rateIsFixed)
        #expect(loan.isDeleted == false)
    }

    @Test func theNewestStatementWins() {
        var loan = Loan(groupID: group, kind: Loan.Kind.mortgage, name: "M", amount: Money(minorUnits: 100),
                        startDate: day, rateMilliPercent: 6000)
        let older = Loan.StatementBalance(date: day, balance: Money(minorUnits: 90))
        let newer = Loan.StatementBalance(date: day.addingTimeInterval(86_400), balance: Money(minorUnits: 80))
        loan.statements = [newer, older]
        #expect(loan.latestStatement == newer)
    }

    /// Not known yet: an app sets a loan aside and a server refuses one, until
    /// the store and the server both handle it.
    @Test func aLoanIsNotYetAKnownType() {
        #expect(!RecordType.loan.isKnown)
    }
}
