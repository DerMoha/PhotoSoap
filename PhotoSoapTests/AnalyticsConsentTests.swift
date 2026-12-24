import XCTest
@testable import PhotoSoap

@MainActor
final class AnalyticsConsentTests: XCTestCase {
    func testNothingIsSentBeforeOnboardingChoice() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AnalyticsConsentTests.\(UUID().uuidString)"))
        let sink = CountingSink()
        let privacy = PrivacyCollectionService(
            analyticsService: AnalyticsService(defaults: defaults, recorder: { _ in }),
            aggregateMetricsService: AggregateMetricsService(defaults: defaults, sink: sink)
        )

        privacy.registerInstallIfNeeded()
        XCTAssertNil(privacy.flushPendingMetricsIfNeeded())
        XCTAssertNil(defaults.string(forKey: AggregateMetricsService.installIDKey))

        privacy.setEnabled(true)
        await privacy.flushPendingMetricsIfNeeded()?.value
        let count = await sink.count
        XCTAssertEqual(count, 1)
    }
}

private actor CountingSink: AggregateMetricsSink {
    nonisolated var isConfigured: Bool { true }
    private(set) var count = 0

    func send(_ payload: AggregateMetricsPayload) async throws { count += 1 }
}
