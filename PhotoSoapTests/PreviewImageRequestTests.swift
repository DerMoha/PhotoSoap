import XCTest
@testable import PhotoSoap

final class PreviewImageRequestTests: XCTestCase {
    func testFullQualityImageWinsOverDegradedImage() throws {
        let recorder = Recorder()
        let request = recorder.makeRequest()

        request.receive(image: UIImage(), isDegraded: true, error: nil)
        XCTAssertTrue(recorder.results.isEmpty)
        request.receive(image: UIImage(), isDegraded: false, error: nil)
        request.timeOut()

        XCTAssertEqual(recorder.results.count, 1)
        XCTAssertFalse(try XCTUnwrap(recorder.results.first).get().isDegraded)
        XCTAssertTrue(recorder.cancelledIDs.isEmpty)
    }

    func testOfflineErrorFallsBackToDegradedImage() throws {
        let recorder = Recorder()
        let request = recorder.makeRequest()

        request.receive(image: UIImage(), isDegraded: true, error: nil)
        request.receive(image: nil, isDegraded: false, error: URLError(.notConnectedToInternet))

        XCTAssertTrue(try XCTUnwrap(recorder.results.first).get().isDegraded)
    }

    func testSlowDownloadUsesDegradedImageOnceAvailable() throws {
        let recorder = Recorder()
        let request = recorder.makeRequest()
        request.setRequestID(7)

        request.acceptDegradedImage()
        XCTAssertTrue(recorder.results.isEmpty)
        request.receive(image: UIImage(), isDegraded: true, error: nil)

        XCTAssertTrue(try XCTUnwrap(recorder.results.first).get().isDegraded)
        XCTAssertEqual(recorder.cancelledIDs, [7])
    }

    func testTimeoutWithoutImageFailsAndCancelsLateRequestID() {
        let recorder = Recorder()
        let request = recorder.makeRequest()

        request.timeOut()
        request.setRequestID(9)

        XCTAssertEqual(recorder.results.count, 1)
        XCTAssertThrowsError(try recorder.results[0].get())
        XCTAssertEqual(recorder.cancelledIDs, [9])
    }
}

private final class Recorder: @unchecked Sendable {
    private(set) var results: [Result<PreviewImage, Error>] = []
    private(set) var cancelledIDs: [Int32] = []

    func makeRequest() -> PreviewImageRequest {
        PreviewImageRequest(
            completion: { self.results.append($0) },
            cancelRequest: { self.cancelledIDs.append($0) }
        )
    }
}
