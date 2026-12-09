import Foundation
import Testing
import WellSpentCrypto
import WellSpentModel

/// The home record's shape, the contract the server and every app build
/// against (the loans design, 2026-12-09).
@Suite("Home record")
struct HomeRecordTests {
    private let group = GroupID(UUID())
    private let day = Date(timeIntervalSince1970: 1_796_601_600)

    @Test func aHomeKeepsEveryFieldThroughSync() throws {
        var home = Home(groupID: group, name: "Our house")
        home.values = [.init(date: day, value: Money(minorUnits: 65_000_000))]
        home.incomeRepeatIDs = [RecordID(UUID())]
        home.costRepeatIDs = [RecordID(UUID()), RecordID(UUID())]
        home.costBudgetIDs = [BudgetID(UUID())]
        let read = try JSONDecoder().decode(Home.self, from: JSONEncoder().encode(home))
        #expect(read == home)
        #expect(Home.recordType.rawValue == "home")
    }

    @Test func listsLeftOutReadAsEmpty() throws {
        let json = """
        {"id":"\(UUID().uuidString)","groupID":"\(UUID().uuidString)","name":"Home","createdAt":0,"updatedAt":0}
        """
        let home = try JSONDecoder().decode(Home.self, from: Data(json.utf8))
        #expect(home.values.isEmpty && home.incomeRepeatIDs.isEmpty && home.costRepeatIDs.isEmpty)
        #expect(home.costBudgetIDs.isEmpty && home.isDeleted == false)
    }

    @Test func theNewestValueIsTheHomesValue() {
        var home = Home(groupID: group, name: "Home")
        let older = Home.Value(date: day, value: Money(minorUnits: 60_000_000))
        let newer = Home.Value(date: day.addingTimeInterval(86_400 * 30), value: Money(minorUnits: 65_000_000))
        home.values = [newer, older]
        #expect(home.latestValue == newer)
    }

    @Test func aHomeIsNotYetAKnownType() {
        #expect(!RecordType.home.isKnown)
    }
}
