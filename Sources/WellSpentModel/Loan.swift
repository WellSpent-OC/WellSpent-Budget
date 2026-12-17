import Foundation
import WellSpentCrypto

// MARK: - Loan

extension RecordType {
    /// A debt the person typed in: a mortgage, a car loan, a pay later plan, a
    /// HELOC or a credit card. Not in `known` yet: an app sets a loan aside, and
    /// a server refuses one, until the store and the server both handle it.
    public static let loan = RecordType(rawValue: "loan")
}

/// A debt, as the person typed it from their papers (the loans design,
/// 2026-12-09). Everyone in the group sees it. Only its creator or a manager
/// may change it, as with a transaction.
///
/// Money is `Money` and rates are whole thousandths of a percent, so 6.875%
/// is 6875 and nothing is ever a floating point number.
///
/// A field added later must be optional, or decode with a default, so a
/// loan written by a newer app still reads here.
public struct Loan: SyncedRecord, Equatable {
    /// The kinds this build knows. `kind` stays an open name, so a kind added
    /// later travels and is kept rather than failing the whole record.
    public enum Kind {
        public static let mortgage = "mortgage"
        public static let carLoan = "carLoan"
        public static let payLater = "payLater"
        public static let heloc = "heloc"
        public static let creditCard = "creditCard"
        public static let all: Set<String> = [mortgage, carLoan, payLater, heloc, creditCard]
    }

    /// A balance the person typed from a statement. The newest wins, and the
    /// schedule starts again from it.
    public struct StatementBalance: Codable, Sendable, Equatable {
        public var date: Date
        public var balance: Money
        public init(date: Date, balance: Money) {
            self.date = date
            self.balance = balance
        }
    }

    /// Money taken out of a HELOC. Borrowed, so never income.
    public struct Draw: Codable, Sendable, Equatable {
        public var date: Date
        public var amount: Money
        public init(date: Date, amount: Money) {
            self.date = date
            self.amount = amount
        }
    }

    /// The kinds of HELOC minimum payment this build knows. Open, like `Kind`.
    public struct MinimumRule: Codable, Sendable, Equatable {
        public static let interestOnly = "interestOnly"
        public static let percentOfBalance = "percentOfBalance"
        public static let fixedAmount = "fixedAmount"

        public var kind: String
        /// Thousandths of a percent of the balance, for `percentOfBalance`.
        public var percentMilli: Int?
        /// The amount, for `fixedAmount`.
        public var amount: Money?

        public init(kind: String, percentMilli: Int? = nil, amount: Money? = nil) {
            self.kind = kind
            self.percentMilli = percentMilli
            self.amount = amount
        }
    }

    /// A new rate from a date on, as the person typed it.
    public struct RateChange: Codable, Sendable, Equatable {
        public var date: Date
        public var rateMilliPercent: Int
        public init(date: Date, rateMilliPercent: Int) {
            self.date = date
            self.rateMilliPercent = rateMilliPercent
        }
    }

    public var id: RecordID
    public var groupID: GroupID
    /// Who added it, stamped on the first push, as on a transaction. It never changes.
    public var createdBy: UserID?
    public var kind: String
    public var name: String
    public var lender: String?
    /// The last four characters of the loan or card number, never the whole number.
    public var accountLast4: String?
    /// The starting amount, or the credit limit for a HELOC or a card.
    public var amount: Money?
    public var startDate: Date?
    /// Nil means no rate was typed, which is not the same as 0%.
    public var rateMilliPercent: Int?
    public var rateChanges: [RateChange]
    public var rateIsFixed: Bool
    /// The length of a fixed loan, in months.
    public var termMonths: Int?
    /// The payment as typed. Nil means it is worked out from the amount, rate and length.
    public var paymentAmount: Money?
    /// The part of the payment that is tax and insurance, not the loan.
    public var escrowAmount: Money?
    /// Paid each month on top of the payment, against the balance.
    public var extraAmount: Money?
    /// The day of the month it is due. 32 means the month's last day, as `RepeatRule.day`.
    public var paymentDay: Int?
    /// The repeat that makes the payment. Its bills are the loan's regular payments.
    public var paymentRepeatID: RecordID?
    /// Where the payment is spent, when no repeat makes it.
    public var budgetID: BudgetID?
    /// The house, or the home the person owns, this loan belongs to.
    public var placeLink: RecordID?
    public var statements: [StatementBalance]

    // A HELOC.
    public var drawPeriodEnd: Date?
    public var repayMonths: Int?
    public var draws: [Draw]
    public var minimumRule: MinimumRule?
    /// "I use this as my checking account": its room counts as cash you can spend.
    public var usedAsChecking: Bool

    // A credit card.
    public var statementCloseDay: Int?
    public var minimumAmount: Money?
    public var promoEnd: Date?
    public var promoRateMilliPercent: Int?
    /// A store card that charges the interest back if the balance isn't paid
    /// off by `promoEnd`.
    public var chargesBackInterest: Bool

    // A pay later plan.
    /// "month" today. "twoWeeks" waits for a repeat that can make one.
    public var installmentEvery: String?

    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public static var recordType: RecordType { .loan }

    public init(groupID: GroupID, kind: String, name: String, amount: Money? = nil, startDate: Date? = nil,
                rateMilliPercent: Int? = nil, rateIsFixed: Bool = true, id: RecordID = RecordID(),
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.groupID = groupID
        self.kind = kind
        self.name = name
        self.amount = amount
        self.startDate = startDate
        self.rateMilliPercent = rateMilliPercent
        self.rateIsFixed = rateIsFixed
        statements = []
        draws = []
        rateChanges = []
        usedAsChecking = false
        chargesBackInterest = false
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        isDeleted = false
    }

    /// Whether this build knows the kind. One it doesn't is kept and shown plainly.
    public var isKnownKind: Bool { Kind.all.contains(kind) }

    /// The balance the person last typed, if any.
    public var latestStatement: StatementBalance? { statements.max { $0.date < $1.date } }

    private enum CodingKeys: String, CodingKey {
        case id, groupID, createdBy, kind, name, lender, accountLast4, amount, startDate, rateMilliPercent,
             rateChanges, extraAmount, minimumRule, chargesBackInterest,
             rateIsFixed, termMonths, paymentAmount, escrowAmount, paymentDay, paymentRepeatID, budgetID,
             placeLink, statements, drawPeriodEnd, repayMonths, draws, usedAsChecking, statementCloseDay,
             minimumAmount, promoEnd, promoRateMilliPercent, installmentEvery, createdAt, updatedAt, isDeleted
    }

    /// Lists and switches a newer or older app may leave out read as empty and off.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(RecordID.self, forKey: .id)
        groupID = try c.decode(GroupID.self, forKey: .groupID)
        createdBy = try c.decodeIfPresent(UserID.self, forKey: .createdBy)
        kind = try c.decode(String.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        lender = try c.decodeIfPresent(String.self, forKey: .lender)
        accountLast4 = try c.decodeIfPresent(String.self, forKey: .accountLast4)
        amount = try c.decodeIfPresent(Money.self, forKey: .amount)
        startDate = try c.decodeIfPresent(Date.self, forKey: .startDate)
        rateMilliPercent = try c.decodeIfPresent(Int.self, forKey: .rateMilliPercent)
        rateChanges = try c.decodeIfPresent([RateChange].self, forKey: .rateChanges) ?? []
        extraAmount = try c.decodeIfPresent(Money.self, forKey: .extraAmount)
        minimumRule = try c.decodeIfPresent(MinimumRule.self, forKey: .minimumRule)
        chargesBackInterest = try c.decodeIfPresent(Bool.self, forKey: .chargesBackInterest) ?? false
        rateIsFixed = try c.decodeIfPresent(Bool.self, forKey: .rateIsFixed) ?? true
        termMonths = try c.decodeIfPresent(Int.self, forKey: .termMonths)
        paymentAmount = try c.decodeIfPresent(Money.self, forKey: .paymentAmount)
        escrowAmount = try c.decodeIfPresent(Money.self, forKey: .escrowAmount)
        paymentDay = try c.decodeIfPresent(Int.self, forKey: .paymentDay)
        paymentRepeatID = try c.decodeIfPresent(RecordID.self, forKey: .paymentRepeatID)
        budgetID = try c.decodeIfPresent(BudgetID.self, forKey: .budgetID)
        placeLink = try c.decodeIfPresent(RecordID.self, forKey: .placeLink)
        statements = try c.decodeIfPresent([StatementBalance].self, forKey: .statements) ?? []
        drawPeriodEnd = try c.decodeIfPresent(Date.self, forKey: .drawPeriodEnd)
        repayMonths = try c.decodeIfPresent(Int.self, forKey: .repayMonths)
        draws = try c.decodeIfPresent([Draw].self, forKey: .draws) ?? []
        usedAsChecking = try c.decodeIfPresent(Bool.self, forKey: .usedAsChecking) ?? false
        statementCloseDay = try c.decodeIfPresent(Int.self, forKey: .statementCloseDay)
        minimumAmount = try c.decodeIfPresent(Money.self, forKey: .minimumAmount)
        promoEnd = try c.decodeIfPresent(Date.self, forKey: .promoEnd)
        promoRateMilliPercent = try c.decodeIfPresent(Int.self, forKey: .promoRateMilliPercent)
        installmentEvery = try c.decodeIfPresent(String.self, forKey: .installmentEvery)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
    }
}
