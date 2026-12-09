import Foundation
import WellSpentCrypto

// MARK: - Home

extension RecordType {
    /// A home the person owns and lives in, as opposed to a rental house in
    /// Properties. Not in `known` yet, for the same reason as `loan`.
    public static let home = RecordType(rawValue: "home")
}

/// A home the person owns (the loans design, 2026-12-09, decided the same day
/// as a core record so Debt shows it without Properties). It is
/// typed in, never imported. Everyone in the group sees it. Only its creator or
/// a manager may change it.
///
/// Its money in and money out are ordinary budget items the person picks, so
/// each counts once: the home only names them. Its loans point at it through
/// `Loan.placeLink`.
public struct Home: SyncedRecord, Equatable {
    /// A value the person typed, kept as history. The newest is the home's value.
    public struct Value: Codable, Sendable, Equatable {
        public var date: Date
        public var value: Money
        public init(date: Date, value: Money) {
            self.date = date
            self.value = value
        }
    }

    public var id: RecordID
    public var groupID: GroupID
    /// Who added it, stamped on the first push. It never changes.
    public var createdBy: UserID?
    public var name: String
    public var values: [Value]
    /// The repeats that bring money in for this home, such as basement rent.
    public var incomeRepeatIDs: [RecordID]
    /// The repeats that are this home's costs: utilities, HOA dues and the rest.
    public var costRepeatIDs: [RecordID]
    /// Budgets whose spending is this home's, such as upkeep and repairs.
    public var costBudgetIDs: [BudgetID]
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public static var recordType: RecordType { .home }

    public init(groupID: GroupID, name: String, id: RecordID = RecordID(), createdAt: Date = Date(),
                updatedAt: Date = Date()) {
        self.id = id
        self.groupID = groupID
        self.name = name
        values = []
        incomeRepeatIDs = []
        costRepeatIDs = []
        costBudgetIDs = []
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        isDeleted = false
    }

    /// The value the person last typed, if any.
    public var latestValue: Value? { values.max { $0.date < $1.date } }

    private enum CodingKeys: String, CodingKey {
        case id, groupID, createdBy, name, values, incomeRepeatIDs, costRepeatIDs, costBudgetIDs,
             createdAt, updatedAt, isDeleted
    }

    /// Lists a newer or older app may leave out read as empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(RecordID.self, forKey: .id)
        groupID = try c.decode(GroupID.self, forKey: .groupID)
        createdBy = try c.decodeIfPresent(UserID.self, forKey: .createdBy)
        name = try c.decode(String.self, forKey: .name)
        values = try c.decodeIfPresent([Value].self, forKey: .values) ?? []
        incomeRepeatIDs = try c.decodeIfPresent([RecordID].self, forKey: .incomeRepeatIDs) ?? []
        costRepeatIDs = try c.decodeIfPresent([RecordID].self, forKey: .costRepeatIDs) ?? []
        costBudgetIDs = try c.decodeIfPresent([BudgetID].self, forKey: .costBudgetIDs) ?? []
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
    }
}
