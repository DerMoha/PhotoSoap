import XCTest
import Photos
import SwiftData
@testable import PhotoSoap

@MainActor
final class ReviewLoadingTests: XCTestCase {
    func testReviewedItemsAreKnownBeforeTheFirstItemLoads() async throws {
        let fixture = try Fixture(ids: ["seen-1", "seen-2", "new"], reviewedIDs: ["seen-1", "seen-2"])

        await fixture.viewModel.loadInitialPhoto()

        XCTAssertEqual(fixture.viewModel.currentPhoto?.id, "new")
        XCTAssertFalse(fixture.library.loadedIDs.contains("seen-1"))
        XCTAssertFalse(fixture.library.loadedIDs.contains("seen-2"))
    }

    func testReturningToTheTabKeepsCurrentItemAndUndoHistory() async throws {
        let fixture = try Fixture(ids: ["a", "b", "c"])
        fixture.viewModel.startReviewIfNeeded()
        try await fixture.waitUntil { fixture.viewModel.currentPhoto != nil && !fixture.viewModel.isLoading }
        await fixture.viewModel.performKeepAction()
        let current = fixture.viewModel.currentPhoto?.id

        fixture.viewModel.startReviewIfNeeded()
        await Task.yield()

        XCTAssertEqual(current, "b")
        XCTAssertEqual(fixture.viewModel.currentPhoto?.id, current)
        XCTAssertFalse(fixture.viewModel.isLoading)
        XCTAssertTrue(fixture.viewModel.canUndo)
    }

    func testLoadFailureIsNotReportedAsCompletionAndCanBeRetried() async throws {
        let fixture = try Fixture(ids: ["a"])
        fixture.library.isOffline = true

        await fixture.viewModel.loadInitialPhoto()

        XCTAssertTrue(fixture.viewModel.isLoadFailed)
        XCTAssertFalse(fixture.viewModel.noMorePhotos)

        fixture.library.isOffline = false
        fixture.viewModel.retryLoading()
        try await fixture.waitUntil { fixture.viewModel.currentPhoto != nil }

        XCTAssertEqual(fixture.viewModel.currentPhoto?.id, "a")
        XCTAssertFalse(fixture.viewModel.isLoadFailed)
    }
}

@MainActor
private final class Fixture {
    let library: StubPhotoLibraryService
    let viewModel: PhotoReviewViewModel
    private let container: ModelContainer

    init(ids: [String], reviewedIDs: [String] = []) throws {
        container = try ModelContainer(
            for: UserStats.self, ReviewedPhoto.self, UnlockedAchievement.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let stats = UserStats()
        context.insert(stats)
        reviewedIDs.forEach { context.insert(ReviewedPhoto(id: $0)) }
        try context.save()

        let defaults = try makeDefaults()
        library = StubPhotoLibraryService(ids: ids)
        viewModel = PhotoReviewViewModel(
            photoLibraryService: library,
            reviewAccountingService: ReviewAccountingService(gamificationService: GamificationService()),
            privacyCollectionService: PrivacyCollectionService(
                analyticsService: AnalyticsService(defaults: defaults, recorder: { _ in }),
                aggregateMetricsService: AggregateMetricsService(defaults: defaults, sink: UnconfiguredAggregateMetricsSink())
            ),
            hapticsService: HapticsService(defaults: defaults),
            defaults: defaults
        )
        viewModel.setModelContext(context)
        viewModel.setStats(stats)
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition())
    }
}

private final class StubPhotoLibraryService: PhotoLibraryService {
    var isOffline = false
    private(set) var loadedIDs: [String] = []
    private let ids: [String]

    init(ids: [String]) {
        self.ids = ids
        super.init()
    }

    override func getNextPhoto(excluding excludedIDs: Set<String> = []) async throws -> Photo? {
        guard !isOffline else { throw PhotoLibraryError.itemsUnavailable }
        guard let id = ids.first(where: { !isReviewed($0) && !excludedIDs.contains($0) }) else { return nil }
        loadedIDs.append(id)
        return Photo(asset: StubAsset(identifier: id))
    }
}

private final class StubAsset: PHAsset, @unchecked Sendable {
    private let identifier: String

    init(identifier: String) {
        self.identifier = identifier
        super.init()
    }

    override var localIdentifier: String { identifier }
    override var mediaType: PHAssetMediaType { .image }
}

private func makeDefaults() throws -> UserDefaults {
    try XCTUnwrap(UserDefaults(suiteName: "ReviewLoadingTests.\(UUID().uuidString)"))
}
