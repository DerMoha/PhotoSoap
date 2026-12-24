import UIKit

struct PreviewImage {
    let image: UIImage
    let isDegraded: Bool
}

/// Resolves a Photos image request once, falling back to the local low-resolution image when iCloud is slow or offline.
nonisolated final class PreviewImageRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var degradedImage: UIImage?
    private var acceptsDegradedImage = false
    private var isFinished = false
    private var requestID: Int32?
    private var shouldCancelRequest = false
    private let completion: @Sendable (Result<PreviewImage, Error>) -> Void
    private let cancelRequest: @Sendable (Int32) -> Void

    init(
        completion: @escaping @Sendable (Result<PreviewImage, Error>) -> Void,
        cancelRequest: @escaping @Sendable (Int32) -> Void
    ) {
        self.completion = completion
        self.cancelRequest = cancelRequest
    }

    func setRequestID(_ id: Int32) {
        lock.lock()
        requestID = id
        let shouldCancel = shouldCancelRequest
        lock.unlock()
        if shouldCancel { cancelRequest(id) }
    }

    func receive(image: UIImage?, isDegraded: Bool, error: Error?) {
        if let image, !isDegraded {
            finish(.success(PreviewImage(image: image, isDegraded: false)), cancelsRequest: false)
            return
        }

        lock.lock()
        if let image { degradedImage = image }
        let shouldResolve = acceptsDegradedImage || error != nil || !isDegraded
        lock.unlock()

        if shouldResolve { resolveWithDegradedImage(orFail: error ?? PhotoLibraryError.loadingFailed) }
    }

    /// Stops waiting for full quality, but keeps waiting while no image is available at all.
    func acceptDegradedImage() {
        lock.lock()
        acceptsDegradedImage = true
        let hasImage = degradedImage != nil
        lock.unlock()
        if hasImage { resolveWithDegradedImage(orFail: PhotoLibraryError.loadingFailed) }
    }

    func timeOut() {
        resolveWithDegradedImage(orFail: PhotoLibraryError.loadingFailed)
    }

    func cancel() {
        finish(.failure(CancellationError()), cancelsRequest: true)
    }

    private func resolveWithDegradedImage(orFail error: Error) {
        lock.lock()
        let image = degradedImage
        lock.unlock()
        if let image {
            finish(.success(PreviewImage(image: image, isDegraded: true)), cancelsRequest: true)
        } else {
            finish(.failure(error), cancelsRequest: true)
        }
    }

    private func finish(_ result: Result<PreviewImage, Error>, cancelsRequest: Bool) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        shouldCancelRequest = cancelsRequest
        let id = requestID
        lock.unlock()
        if cancelsRequest, let id { cancelRequest(id) }
        completion(result)
    }
}

nonisolated final class PreviewImageRequestHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var request: PreviewImageRequest?
    private var isCancelled = false

    func install(_ request: PreviewImageRequest) {
        lock.lock()
        self.request = request
        let shouldCancel = isCancelled
        lock.unlock()
        if shouldCancel { request.cancel() }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let request = request
        lock.unlock()
        request?.cancel()
    }
}
