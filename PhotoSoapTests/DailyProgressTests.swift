import XCTest
import SwiftData
@testable import PhotoSoap

final class DailyProgressTests: XCTestCase {
    func testRemovingFirstQueuedItemKeepsDayStreakAlive() {
        let stats = makeStatsWithStreakUntilYesterday()

        stats.incrementReviewed()
        stats.decrementQueuedReview()
        XCTAssertEqual(stats.dayStreak, 30)
        XCTAssertEqual(stats.todayReviewCount, 0)

        stats.incrementReviewed()
        XCTAssertEqual(stats.dayStreak, 31)
        XCTAssertEqual(stats.todayReviewCount, 1)
    }

    func testRemovingItemQueuedYesterdayKeepsTodaysProgress() throws {
        let stats = makeStatsWithStreakUntilYesterday()
        stats.incrementReviewed()

        stats.decrementQueuedReview(reviewedAt: try XCTUnwrap(stats.todayDate).addingTimeInterval(-86_400 * 2))

        XCTAssertEqual(stats.dayStreak, 31)
        XCTAssertEqual(stats.todayReviewCount, 1)
    }

    @MainActor
    func testKeepingDoesNotAdvanceDeleteGoal() {
        let stats = makeStats(challenge: .delete)
        let service = GamificationService()
        let context = makeContext()

        service.processPhotoReview(action: .keep, fileSize: 0, stats: stats, challengeType: .delete, context: context)
        XCTAssertEqual(stats.dailyChallengeProgress, 0)

        service.processPhotoReview(action: .delete, fileSize: 1, stats: stats, challengeType: .delete, context: context)
        XCTAssertEqual(stats.dailyChallengeProgress, 1)
    }

    @MainActor
    func testStreakGoalStartsAtZeroEachDayAndCountsQueuedItems() {
        let stats = makeStats(challenge: .streak)
        stats.currentStreak = 500
        let service = GamificationService()

        XCTAssertEqual(service.getCurrentDailyChallenge(stats: stats).progress(from: stats), 0)
        service.processQueuedDeletionReview(stats: stats, challengeType: .streak, context: makeContext())
        XCTAssertEqual(service.getCurrentDailyChallenge(stats: stats).progress(from: stats), 1)
    }

    private var container: ModelContainer?

    @MainActor
    private func makeContext() -> ModelContext {
        let container = try! ModelContainer(
            for: UserStats.self, ReviewedPhoto.self, UnlockedAchievement.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        return container.mainContext
    }

    private func makeStats(challenge: DailyChallengeType) -> UserStats {
        let stats = UserStats()
        stats.dailyChallengeType = challenge.rawValue
        stats.dailyChallengeDate = Date()
        return stats
    }

    private func makeStatsWithStreakUntilYesterday() -> UserStats {
        let stats = UserStats()
        stats.dayStreak = 30
        stats.todayReviewCount = 12
        stats.todayDate = Calendar.current.date(byAdding: .day, value: -1, to: Date())
        return stats
    }
}
