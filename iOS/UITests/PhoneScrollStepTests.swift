import Foundation
import XCTest
import WellSpentAppCore

/// The scroll step every iPhone test shares (`PhoneTestApp.scrollTo`), on a
/// list longer than the screen. No account and no server.
final class PhoneScrollStepTests: XCTestCase {
    nonisolated(unsafe) private static var dataRootPath: String?
    nonisolated(unsafe) private static var statementsPath: String?

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDown() {
        let app = XCUIApplication()
        if app.state != .notRunning { app.terminate() }
        for path in [Self.dataRootPath, Self.statementsPath].compactMap({ $0 }) {
            try? FileManager.default.removeItem(atPath: path)
        }
        Self.dataRootPath = nil
        Self.statementsPath = nil
        super.tearDown()
    }

    /// The step goes down the list first and back up second. On a slow
    /// runner the way down used the whole time limit, and a thing above
    /// where the list stood was never reached: twice a house's tile, with
    /// the page standing below it (ops#424). The way back up has the limit to
    /// itself, so it is found.
    @MainActor
    func testAThingAboveWhereTheListStandsIsFoundWhenTheWayDownUsedTheTime() throws {
        // 1. Groceries with 24 more rows than the samples gave it, so its
        // list is longer than the screen. Each line goes where Hilltop
        // Grocery went before, so Import takes them all as they are.
        let lines = (1...24).map { (bank: "HILLTOP GROCERY #\($0)", amount: "-\($0).00", daysAgo: 0) }
        let folder = try StatementFolder()
        Self.statementsPath = folder.url.path
        let run = PhoneTestApp()
        Self.dataRootPath = run.dataRoot.path
        run.launch(importing: try folder.write(lines))
        run.importStatement()
        run.tap(AccessibilityID.importConfirm)
        run.waitForTheReviewToClose()

        // 2. The wheel is at the top of the page. The list is swiped until
        // it stands below the wheel, where the wheel is no longer drawn.
        let wheel = run.element(AccessibilityID.budgetWheel)
        XCTAssertTrue(wheel.waitForExistence(timeout: 10), "no wheel. On screen: \(run.visibleTexts())")
        let list = run.app.collectionViews.firstMatch
        for _ in 0..<6 where wheel.exists { list.swipeUp() }
        XCTAssertFalse(wheel.exists, "the list is too short to take the wheel off the screen")

        // 3. With the time limit used up before the way back begins, the
        // step still finds the wheel above.
        XCTAssertTrue(run.scrollTo(AccessibilityID.budgetWheel, now: Self.clockThatRunsOutOnTheWayDown()).exists,
                      "the wheel above the list was not found. On screen: \(run.visibleTexts())")
    }

    /// A clock for `scrollTo` on which the time limit runs out the moment the
    /// step begins, as a slow runner uses it up on the way down: the first
    /// reading is now, and every later one is an hour on.
    private static func clockThatRunsOutOnTheWayDown() -> () -> Date {
        let start = Date()
        var readings = 0
        return {
            readings += 1
            return readings == 1 ? start : start.addingTimeInterval(3600)
        }
    }
}
