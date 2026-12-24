import Foundation
import AVFoundation
import Photos
import PhotosUI
import UIKit
import Combine

// MARK: - Error Types

enum PhotoLibraryError: Error, LocalizedError {
    case accessDenied
    case accessRestricted
    case noPhotosAvailable
    case deletionFailed
    case loadingFailed
    case itemsUnavailable

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return String(localized: "error.accessDenied", defaultValue: "Photo library access was denied. Please enable access in Settings.", table: "LocalizableShared")
        case .accessRestricted:
            return String(localized: "error.accessRestricted", defaultValue: "Photo library access is restricted.", table: "LocalizableShared")
        case .noPhotosAvailable:
            return String(localized: "error.noPhotosAvailable", defaultValue: "No media available to review.", table: "LocalizableShared")
        case .deletionFailed:
            return String(localized: "error.deletionFailed", defaultValue: "Failed to delete the item.", table: "LocalizableShared")
        case .loadingFailed:
            return String(localized: "error.loadingFailed", defaultValue: "Failed to load item.", table: "LocalizableShared")
        case .itemsUnavailable:
            return String(localized: "error.itemsUnavailable", defaultValue: "Some items couldn't be loaded. Check your connection and try again.", table: "LocalizableShared")
        }
    }
}

// MARK: - Authorization

enum PhotoLibraryAuthorizationStatus {
    case notDetermined
    case authorized
    case denied
    case restricted
    case limited

    var hasPhotoAccess: Bool {
        self == .authorized || self == .limited
    }
}

// MARK: - Supporting Types

struct FilterData {
    let albums: [AlbumInfo]
    let availableYears: [Int]
    let availableMonthsByYear: [Int: [Int]]
    let reviewProgress: ReviewCalendarProgress
}

// MARK: - Constants

private enum Constants {
    static let maxPreviewDimension: CGFloat = 800
    static let maxZoomPreviewDimension: CGFloat = 2800
    static let fullQualityWait: TimeInterval = 3
    static let previewTimeout: TimeInterval = 10
    static let maxConsecutiveLoadFailures = 3
    static let cachingThumbnailSize = CGSize(width: 400, height: 400)
}

private final class VideoPlayerItemRequestState: @unchecked Sendable {
    private let lock = NSLock()
    private var requestID: PHImageRequestID = PHInvalidImageRequestID
    private var continuation: CheckedContinuation<AVPlayerItem?, Never>?
    private var isFinished = false

    func setContinuation(_ continuation: CheckedContinuation<AVPlayerItem?, Never>) {
        var shouldResume = false

        lock.lock()
        if isFinished {
            shouldResume = true
        } else {
            self.continuation = continuation
        }
        lock.unlock()

        if shouldResume {
            continuation.resume(returning: nil)
        }
    }

    func setRequestID(_ requestID: PHImageRequestID) -> Bool {
        lock.lock()
        self.requestID = requestID
        let shouldCancelRequest = isFinished
        lock.unlock()
        return shouldCancelRequest
    }

    func complete(_ value: AVPlayerItem?) {
        let continuationToResume: CheckedContinuation<AVPlayerItem?, Never>?

        lock.lock()
        if isFinished {
            continuationToResume = nil
        } else {
            isFinished = true
            continuationToResume = continuation
            continuation = nil
        }
        lock.unlock()

        continuationToResume?.resume(returning: value)
    }

    func cancel() -> PHImageRequestID {
        let continuationToResume: CheckedContinuation<AVPlayerItem?, Never>?
        let requestIDToCancel: PHImageRequestID

        lock.lock()
        if isFinished {
            continuationToResume = nil
            requestIDToCancel = PHInvalidImageRequestID
        } else {
            isFinished = true
            continuationToResume = continuation
            continuation = nil
            requestIDToCancel = requestID
        }
        lock.unlock()

        continuationToResume?.resume(returning: nil)
        return requestIDToCancel
    }
}

// MARK: - PhotoLibraryService

@MainActor
class PhotoLibraryService: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    // MARK: - Published State
    @Published var authorizationStatus: PhotoLibraryAuthorizationStatus = .notDetermined
    @Published var isLoading = false
    @Published var error: PhotoLibraryError?
    @Published var currentFilter: PhotoFilter = .all
    @Published private(set) var currentMediaKind: ReviewMediaKind = .photos
    @Published private(set) var libraryRevision = 0
    @Published private(set) var sortOrder: ReviewSortOrder = .random
    @Published private(set) var isHidingFavorites = true

    // MARK: - Private State
    private let imageManager = PHCachingImageManager()
    private var cachedAssets: PHFetchResult<PHAsset>?
    private var totalAssetCount: Int = 0
    private var assetCursor = ReviewAssetCursor()
    private var sizeOrderedIndices: [Int]?

    private var cachedAlbums: [AlbumInfo] = []
    private var cachedYears: [Int] = []
    private var cachedMonthsByYear: [Int: [Int]] = [:]

    private let excludedSmartAlbumSubtypes: Set<PHAssetCollectionSubtype> = [
        .smartAlbumAllHidden,
        .smartAlbumUserLibrary
    ]

    private var sessionReviewedIDs: Set<String> = []
    private var unavailableAssetIDs: Set<String> = []
    private let assetSizeStore = AssetSizeStore()
    private var cachedPreloadPhotos: [Photo] = []
    private var isObservingPhotoLibrary = false

    // MARK: - Initialization

    override init() {
        super.init()
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    // MARK: - Session Review Tracking

    func setSessionReviewedIDs(_ ids: Set<String>) {
        sessionReviewedIDs = ids
        unavailableAssetIDs.removeAll()
        resetAssetCursor()
    }

    func markReviewed(_ id: String) {
        sessionReviewedIDs.insert(id)
    }

    func unmarkReviewed(_ id: String) {
        sessionReviewedIDs.remove(id)
    }

    func isReviewed(_ id: String) -> Bool {
        sessionReviewedIDs.contains(id)
    }

    /// Counts reviewed items inside the active filter.
    func reviewedAssetCount(in reviewedIDs: Set<String>) -> Int {
        ensureAssetsFetched()
        var count = 0
        cachedAssets?.enumerateObjects { asset, _, _ in
            if reviewedIDs.contains(asset.localIdentifier) { count += 1 }
        }
        return count
    }

    func resetAssetCursor() {
        assetCursor.reset()
        sizeOrderedIndices = nil
    }

    // MARK: - PHPhotoLibraryChangeObserver

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            guard let assets = self.cachedAssets,
                  let changes = changeInstance.changeDetails(for: assets) else {
                return
            }
            self.assetSizeStore.invalidate((changes.changedObjects + changes.removedObjects).map(\.localIdentifier))
            self.cachedAssets = changes.fetchResultAfterChanges
            self.totalAssetCount = self.cachedAssets?.count ?? 0
            self.cachedAlbums = []
            self.cachedYears = []
            self.cachedMonthsByYear = [:]
            self.resetAssetCursor()
            self.libraryRevision += 1
        }
    }

    // MARK: - Authorization

    func checkAuthorizationStatus() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        updateAuthorizationStatus(status)
    }

    nonisolated static func mappedAuthorizationStatus(from status: PHAuthorizationStatus) -> PhotoLibraryAuthorizationStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .limited: return .limited
        @unknown default: return .denied
        }
    }

    private func updateAuthorizationStatus(_ status: PHAuthorizationStatus) {
        authorizationStatus = Self.mappedAuthorizationStatus(from: status)

        if authorizationStatus.hasPhotoAccess {
            startObservingPhotoLibraryIfNeeded()
        } else {
            stopObservingPhotoLibraryIfNeeded()
        }
    }

    func requestAuthorization() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        updateAuthorizationStatus(status)

        if authorizationStatus.hasPhotoAccess {
            refreshLibrary()
        } else {
            invalidateCaches()
        }

        return status == .authorized || status == .limited
    }

    func presentLimitedLibraryPicker() {
        guard authorizationStatus == .limited else {
            openAppSettings()
            return
        }

        guard let presenter = activeViewController() else {
            openAppSettings()
            return
        }

        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshLibraryAccessState()
                self?.libraryRevision += 1
            }
        }
    }

    func openAppSettings() {
        guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else {
            return
        }
        UIApplication.shared.open(settingsURL)
    }

    // MARK: - Photo Fetching

    private func ensureAssetsFetched() {
        guard authorizationStatus.hasPhotoAccess else {
            cachedAssets = nil
            totalAssetCount = 0
            resetAssetCursor()
            return
        }

        guard cachedAssets == nil else { return }

        resetAssetCursor()

        switch currentFilter {
        case .all:
            let options = Self.makeFetchOptions(dateInterval: nil, mediaKind: currentMediaKind, oldestFirst: sortOrder == .oldestFirst, hidesFavorites: isHidingFavorites)
            cachedAssets = PHAsset.fetchAssets(with: options)
        case .year(let year):
            let interval = dateIntervalForYear(year)
            let options = Self.makeFetchOptions(dateInterval: interval, mediaKind: currentMediaKind, oldestFirst: sortOrder == .oldestFirst, hidesFavorites: isHidingFavorites)
            cachedAssets = PHAsset.fetchAssets(with: options)
        case .month(let year, let month):
            let interval = dateIntervalForMonth(year: year, month: month)
            let options = Self.makeFetchOptions(dateInterval: interval, mediaKind: currentMediaKind, oldestFirst: sortOrder == .oldestFirst, hidesFavorites: isHidingFavorites)
            cachedAssets = PHAsset.fetchAssets(with: options)
        case .album(let identifier, _):
            guard let collection = fetchAssetCollection(identifier: identifier) else {
                cachedAssets = nil
                totalAssetCount = 0
                resetAssetCursor()
                return
            }
            let options = Self.makeFetchOptions(dateInterval: nil, mediaKind: currentMediaKind, oldestFirst: sortOrder == .oldestFirst, hidesFavorites: isHidingFavorites)
            cachedAssets = PHAsset.fetchAssets(in: collection, options: options)
        }

        totalAssetCount = cachedAssets?.count ?? 0
    }

    func getNextPhoto(excluding excludedIDs: Set<String> = []) async throws -> Photo? {
        try Task.checkCancellation()
        ensureAssetsFetched()

        guard let assets = cachedAssets, totalAssetCount > 0 else {
            return nil
        }

        if sortOrder == .largestFirst && sizeOrderedIndices == nil {
            var sizes: [Int64?] = []
            let revision = libraryRevision
            for index in 0..<assets.count {
                try Task.checkCancellation()
                sizes.append(knownFileSize(for: assets.object(at: index)))
                if index.isMultiple(of: 64) { await Task.yield() }
                guard cachedAssets === assets, libraryRevision == revision, sortOrder == .largestFirst else {
                    return try await getNextPhoto(excluding: excludedIDs)
                }
            }
            sizeOrderedIndices = AssetSizeOrdering.indices(for: sizes)
            assetSizeStore.persist()
        }

        var consecutiveFailures = 0

        while let index = assetCursor.nextIndex(count: assets.count, order: sortOrder) {
            let asset = assets.object(at: sizeOrderedIndices?[index] ?? index)

            if sessionReviewedIDs.contains(asset.localIdentifier)
                || excludedIDs.contains(asset.localIdentifier)
                || unavailableAssetIDs.contains(asset.localIdentifier) {
                continue
            }

            do {
                return try await loadPhoto(from: asset)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                unavailableAssetIDs.insert(asset.localIdentifier)
                consecutiveFailures += 1
                guard consecutiveFailures < Constants.maxConsecutiveLoadFailures else {
                    throw PhotoLibraryError.itemsUnavailable
                }
                // The library or filter may have changed while the image was loading.
                guard cachedAssets === assets else {
                    return try await getNextPhoto(excluding: excludedIDs)
                }
            }
        }

        guard unavailableAssetIDs.isEmpty else {
            // Unloaded items were never reviewed, so the next attempt starts over with them.
            unavailableAssetIDs.removeAll()
            resetAssetCursor()
            throw PhotoLibraryError.itemsUnavailable
        }

        return nil
    }

    func preloadPhotos(count: Int = 3) async -> [Photo] {
        stopCachingAssets(for: cachedPreloadPhotos)

        var photos: [Photo] = []
        var temporaryExcluded = Set<String>()
        var attempts = 0
        let maxAttempts = count * 3

        while photos.count < count && attempts < maxAttempts {
            attempts += 1
            if let photo = try? await getNextPhoto() {
                if !temporaryExcluded.contains(photo.id) {
                    photos.append(photo)
                    temporaryExcluded.insert(photo.id)
                }
            } else {
                break
            }
        }

        cachedPreloadPhotos = photos
        startCachingAssets(for: photos)

        return photos
    }

    private func startCachingAssets(for photos: [Photo]) {
        guard !photos.isEmpty else { return }
        let assets = photos.map { $0.asset }
        imageManager.startCachingImages(for: assets, targetSize: Constants.cachingThumbnailSize, contentMode: .aspectFit, options: nil)
    }

    private func stopCachingAssets(for photos: [Photo]) {
        guard !photos.isEmpty else { return }
        let assets = photos.map { $0.asset }
        imageManager.stopCachingImages(for: assets, targetSize: Constants.cachingThumbnailSize, contentMode: .aspectFit, options: nil)
    }

    private func loadPhoto(from asset: PHAsset) async throws -> Photo {
        let maxDimension = Constants.maxPreviewDimension
        let scale = min(maxDimension / CGFloat(asset.pixelWidth), maxDimension / CGFloat(asset.pixelHeight), 1.0)
        let targetSize = CGSize(
            width: CGFloat(asset.pixelWidth) * scale,
            height: CGFloat(asset.pixelHeight) * scale
        )

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        options.resizeMode = .fast

        let imageManager = imageManager
        let holder = PreviewImageRequestHolder()
        let preview = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PreviewImage, Error>) in
                let request = PreviewImageRequest(
                    completion: { continuation.resume(with: $0) },
                    cancelRequest: { imageManager.cancelImageRequest($0) }
                )
                holder.install(request)

                let requestID = imageManager.requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    request.receive(
                        image: image,
                        isDegraded: info?[PHImageResultIsDegradedKey] as? Bool ?? false,
                        error: info?[PHImageErrorKey] as? Error
                    )
                }
                request.setRequestID(requestID)

                DispatchQueue.main.asyncAfter(deadline: .now() + Constants.fullQualityWait) {
                    request.acceptDegradedImage()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + Constants.previewTimeout) {
                    request.timeOut()
                }
            }
        } onCancel: {
            holder.cancel()
        }

        return Photo(asset: asset, image: preview.image, isPreviewDegraded: preview.isDegraded)
    }

    func fetchHighResolutionPreviewImage(for asset: PHAsset) async -> UIImage? {
        let targetSize = previewTargetSize(for: asset)
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        options.resizeMode = .fast

        return await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            var hasResumed = false

            imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let isCancelled = info?[PHImageCancelledKey] as? Bool ?? false
                if isCancelled {
                    guard !hasResumed else { return }
                    hasResumed = true
                    continuation.resume(returning: nil)
                    return
                }

                if let error = info?[PHImageErrorKey] as? Error {
#if DEBUG
                    print("PhotoSoap: Failed to load high-resolution preview: \(error.localizedDescription)")
#endif
                    guard !hasResumed else { return }
                    hasResumed = true
                    continuation.resume(returning: nil)
                    return
                }

                let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                guard !isDegraded else { return }
                guard !hasResumed else { return }

                hasResumed = true
                continuation.resume(returning: image)
            }
        }
    }

    func fetchHighResolutionPreviewImage(for photo: Photo) async -> UIImage? {
        await fetchHighResolutionPreviewImage(for: photo.asset)
    }

    func exportShareFile(for photo: Photo) async throws -> URL {
        let resources = PHAssetResource.assetResources(for: photo.asset)
        let preferredType: PHAssetResourceType = photo.isVideo ? .fullSizeVideo : .fullSizePhoto
        let fallbackType: PHAssetResourceType = photo.isVideo ? .video : .photo
        guard let resource = resources.first(where: { $0.type == preferredType })
            ?? resources.first(where: { $0.type == fallbackType }) else {
            throw PhotoLibraryError.loadingFailed
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(resource.originalFilename)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func fetchVideoPlayerItem(for asset: PHAsset) async -> AVPlayerItem? {
        guard asset.mediaType == .video else { return nil }

        let options = PHVideoRequestOptions()
        options.deliveryMode = .automatic
        options.isNetworkAccessAllowed = true
        let requestState = VideoPlayerItemRequestState()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AVPlayerItem?, Never>) in
                requestState.setContinuation(continuation)

                guard !Task.isCancelled else {
                    _ = requestState.cancel()
                    return
                }

                let requestID = imageManager.requestPlayerItem(forVideo: asset, options: options) { playerItem, info in
                    if let error = info?[PHImageErrorKey] as? Error {
#if DEBUG
                        print("PhotoSoap: Failed to load video preview: \(error.localizedDescription)")
#endif
                    }

                    let isCancelled = info?[PHImageCancelledKey] as? Bool ?? false
                    guard !isCancelled else {
                        requestState.complete(nil)
                        return
                    }

                    requestState.complete(playerItem)
                }

                if requestState.setRequestID(requestID) {
                    imageManager.cancelImageRequest(requestID)
                }
            }
        } onCancel: {
            Task { @MainActor in
                let requestID = requestState.cancel()
                if requestID != PHInvalidImageRequestID {
                    self.imageManager.cancelImageRequest(requestID)
                }
            }
        }
    }

    func fetchVideoPlayerItem(for photo: Photo) async -> AVPlayerItem? {
        await fetchVideoPlayerItem(for: photo.asset)
    }

    func fetchThumbnail(for photo: Photo, targetSize: CGSize) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isSynchronous = false
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast

        return await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            var hasResumed = false

            imageManager.requestImage(
                for: photo.asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                guard !hasResumed else { return }

                let isCancelled = info?[PHImageCancelledKey] as? Bool ?? false
                if isCancelled {
                    hasResumed = true
                    continuation.resume(returning: nil)
                    return
                }

                if let image {
                    hasResumed = true
                    continuation.resume(returning: image)
                    return
                }

                let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                guard !isDegraded else { return }

                hasResumed = true
                continuation.resume(returning: nil)
            }
        }
    }

    private func previewTargetSize(for asset: PHAsset) -> CGSize {
        let screenScale = UIScreen.main.scale
        let screenBounds = UIScreen.main.bounds
        let baseLongEdge = max(screenBounds.width, screenBounds.height) * screenScale * 2
        let assetLongEdge = CGFloat(max(asset.pixelWidth, asset.pixelHeight))
        let maxDimension = max(Constants.maxPreviewDimension, min(Constants.maxZoomPreviewDimension, baseLongEdge))
        let scale = min(maxDimension / assetLongEdge, 1.0)

        return CGSize(
            width: CGFloat(asset.pixelWidth) * scale,
            height: CGFloat(asset.pixelHeight) * scale
        )
    }

    // MARK: - File Size

    /// Returns the original photo/video resource size, not recovered device storage.
    func knownFileSize(for asset: PHAsset) -> Int64? {
        if let bytes = assetSizeStore.size(for: asset.localIdentifier, modificationDate: asset.modificationDate) {
            return bytes
        }
        guard #available(iOS 27, *),
              let resource = originalResource(for: asset),
              let bytes = resource.dataSize, bytes > 0 else { return nil }
        assetSizeStore.set(Int64(bytes), for: asset.localIdentifier, modificationDate: asset.modificationDate)
        return Int64(bytes)
    }

    func fetchFileSize(for photo: Photo, allowResourceRead: Bool = true) async -> Int64? {
        if let bytes = knownFileSize(for: photo.asset) {
            assetSizeStore.persist()
            return bytes
        }
        // Newer systems use metadata only. Older systems can measure one local item.
        if #available(iOS 27, *) { return nil }
        guard allowResourceRead, !Task.isCancelled,
              let resource = originalResource(for: photo.asset) else { return nil }
        let revision = libraryRevision
        let bytes = await readResourceSize(resource)
        guard !Task.isCancelled, libraryRevision == revision, let bytes else { return nil }
        assetSizeStore.set(bytes, for: photo.id, modificationDate: photo.asset.modificationDate)
        assetSizeStore.persist()
        return bytes
    }

    private func readResourceSize(_ resource: PHAssetResource) async -> Int64? {
        let manager = PHAssetResourceManager.default()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let request = ResourceSizeRequestHolder()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let state = ResourceSizeRequest(
                    completion: { continuation.resume(returning: $0) },
                    cancelRequest: { manager.cancelDataRequest($0) }
                )
                request.install(state)
                guard !Task.isCancelled else {
                    state.cancel()
                    return
                }
                let id = manager.requestData(for: resource, options: options) {
                    state.receive($0)
                } completionHandler: { error in
                    state.finish(succeeded: error == nil)
                }
                state.setRequestID(id)
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    state.cancel()
                }
            }
        } onCancel: {
            request.cancel()
        }
    }

    private func originalResource(for asset: PHAsset) -> PHAssetResource? {
        let type: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
        return PHAssetResource.assetResources(for: asset).first { $0.type == type }
    }

    func fetchAssets(withLocalIdentifiers identifiers: [String]) -> [String: PHAsset] {
        guard authorizationStatus.hasPhotoAccess, !identifiers.isEmpty else { return [:] }

        let fetchedAssets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var assetsByIdentifier: [String: PHAsset] = [:]

        fetchedAssets.enumerateObjects { asset, _, _ in
            assetsByIdentifier[asset.localIdentifier] = asset
        }

        return assetsByIdentifier
    }

    func photos(withLocalIdentifiers identifiers: [String], fileSizesByIdentifier: [String: Int64] = [:]) -> [String: Photo] {
        let assetsByIdentifier = fetchAssets(withLocalIdentifiers: identifiers)
        return assetsByIdentifier.mapValues { asset in
            Photo(asset: asset, fileSize: fileSizesByIdentifier[asset.localIdentifier] ?? 0)
        }
    }

    func availablePhotoIDs(withLocalIdentifiers identifiers: [String]) -> Set<String> {
        Set(fetchAssets(withLocalIdentifiers: identifiers).keys)
    }

    // MARK: - Deletion

    func deletePhoto(_ photo: Photo) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets([photo.asset] as NSFastEnumeration)
        }
    }

    func deletePhotos(_ photos: [Photo]) async throws {
        let assets = photos.map { $0.asset }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
        }
    }

    nonisolated static func isDeletionCancellation(_ error: Error) -> Bool {
        (error as NSError).code == 3072
    }

    // MARK: - Library Refresh

    func getTotalPhotoCount() -> Int {
        ensureAssetsFetched()
        return totalAssetCount
    }

    func refreshLibrary() {
        invalidateCaches()
        guard authorizationStatus.hasPhotoAccess else { return }
        ensureAssetsFetched()
    }

    func refreshLibraryAccessState() {
        checkAuthorizationStatus()

        if authorizationStatus.hasPhotoAccess {
            refreshLibrary()
        } else {
            invalidateCaches()
        }
    }

    private func invalidateCaches() {
        cachedAssets = nil
        totalAssetCount = 0
        resetAssetCursor()
        cachedAlbums = []
        cachedYears = []
        cachedMonthsByYear = [:]
    }

    private func startObservingPhotoLibraryIfNeeded() {
        guard !isObservingPhotoLibrary else { return }
        PHPhotoLibrary.shared().register(self)
        isObservingPhotoLibrary = true
    }

    private func stopObservingPhotoLibraryIfNeeded() {
        guard isObservingPhotoLibrary else { return }
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
        isObservingPhotoLibrary = false
    }

    // MARK: - Filtering

    func setFilter(_ filter: PhotoFilter) {
        guard filter != currentFilter else { return }
        currentFilter = filter
        cachedAssets = nil
        totalAssetCount = 0
        resetAssetCursor()
    }

    func setSortOrder(_ order: ReviewSortOrder) {
        guard order != sortOrder else { return }
        sortOrder = order
        cachedAssets = nil
        totalAssetCount = 0
        resetAssetCursor()
    }

    func setHidesFavorites(_ hidesFavorites: Bool) {
        guard hidesFavorites != isHidingFavorites else { return }
        isHidingFavorites = hidesFavorites
        invalidateCaches()
    }

    func setMediaKind(_ mediaKind: ReviewMediaKind) {
        guard mediaKind != currentMediaKind else { return }
        currentMediaKind = mediaKind
        invalidateCaches()
    }

    func loadFilterData(reviewedIDs: Set<String> = []) async -> FilterData {
        let excludedSubtypes = excludedSmartAlbumSubtypes
        let hidesFavorites = isHidingFavorites
        let mediaKind = currentMediaKind
        let revision = libraryRevision
        let filterData = await Task.detached(priority: .userInitiated) {
            Self.buildFilterData(mediaKind: mediaKind, excludedSmartAlbumSubtypes: excludedSubtypes, hidesFavorites: hidesFavorites, reviewedIDs: reviewedIDs)
        }.value

        if mediaKind == currentMediaKind && hidesFavorites == isHidingFavorites && revision == libraryRevision {
            cachedAlbums = filterData.albums
            cachedYears = filterData.availableYears
            cachedMonthsByYear = filterData.availableMonthsByYear
        }
        return filterData
    }

    func fetchAlbums() -> [AlbumInfo] {
        Self.buildAlbums(mediaKind: currentMediaKind, excludedSmartAlbumSubtypes: excludedSmartAlbumSubtypes, hidesFavorites: isHidingFavorites)
    }

    func getAvailableYears() -> [Int] {
        buildYearMonthCacheIfNeeded()
        return cachedYears
    }

    func getAvailableMonths(for year: Int) -> [Int] {
        buildYearMonthCacheIfNeeded()
        return cachedMonthsByYear[year] ?? []
    }

    private func buildYearMonthCacheIfNeeded() {
        guard cachedYears.isEmpty else { return }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }

            let mediaKind = await self.currentMediaKind
            let hidesFavorites = await self.isHidingFavorites
            let options = Self.makeFetchOptions(dateInterval: nil, mediaKind: mediaKind, hidesFavorites: hidesFavorites)
            let assets = PHAsset.fetchAssets(with: options)
            let calendar = Calendar.current
            var years = Set<Int>()
            var monthsByYear: [Int: Set<Int>] = [:]

            assets.enumerateObjects { asset, _, _ in
                guard let date = asset.creationDate else { return }
                let year = calendar.component(.year, from: date)
                let month = calendar.component(.month, from: date)
                years.insert(year)
                monthsByYear[year, default: []].insert(month)
            }

            let sortedYears = years.sorted(by: >)
            let sortedMonths = monthsByYear.mapValues { $0.sorted() }

            await MainActor.run {
                self.cachedYears = sortedYears
                self.cachedMonthsByYear = sortedMonths
            }
        }
    }

    // MARK: - Static Helpers

    private nonisolated static func buildFilterData(mediaKind: ReviewMediaKind, excludedSmartAlbumSubtypes: Set<PHAssetCollectionSubtype>, hidesFavorites: Bool, reviewedIDs: Set<String>) -> FilterData {
        let albums = buildAlbums(mediaKind: mediaKind, excludedSmartAlbumSubtypes: excludedSmartAlbumSubtypes, hidesFavorites: hidesFavorites)
        let options = makeFetchOptions(dateInterval: nil, mediaKind: mediaKind, hidesFavorites: hidesFavorites)
        let assets = PHAsset.fetchAssets(with: options)
        let calendar = Calendar.current
        var reviewProgress = ReviewCalendarProgress()

        assets.enumerateObjects { asset, _, _ in
            reviewProgress.record(
                creationDate: asset.creationDate,
                isReviewed: reviewedIDs.contains(asset.localIdentifier),
                calendar: calendar
            )
        }

        return FilterData(
            albums: albums,
            availableYears: reviewProgress.monthsByYear.keys.sorted(by: >),
            availableMonthsByYear: reviewProgress.monthsByYear.mapValues { $0.keys.sorted() },
            reviewProgress: reviewProgress
        )
    }

    private nonisolated static func buildAlbums(mediaKind: ReviewMediaKind, excludedSmartAlbumSubtypes: Set<PHAssetCollectionSubtype>, hidesFavorites: Bool) -> [AlbumInfo] {
        var albums: [AlbumInfo] = []
        let options = makeFetchOptions(dateInterval: nil, mediaKind: mediaKind, hidesFavorites: hidesFavorites)

        let userAlbumCollections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        userAlbumCollections.enumerateObjects { collection, _, _ in
            let assets = PHAsset.fetchAssets(in: collection, options: options)
            guard assets.count > 0 else { return }
            let title = collection.localizedTitle ?? "Untitled Album"
            albums.append(
                AlbumInfo(
                    id: collection.localIdentifier,
                    title: title,
                    count: assets.count,
                    collectionType: collection.assetCollectionType,
                    collectionSubtype: collection.assetCollectionSubtype
                )
            )
        }

        let smartAlbumCollections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
        smartAlbumCollections.enumerateObjects { collection, _, _ in
            guard !excludedSmartAlbumSubtypes.contains(collection.assetCollectionSubtype) else { return }
            let assets = PHAsset.fetchAssets(in: collection, options: options)
            guard assets.count > 0 else { return }
            let title = collection.localizedTitle ?? "Untitled Album"
            albums.append(
                AlbumInfo(
                    id: collection.localIdentifier,
                    title: title,
                    count: assets.count,
                    collectionType: collection.assetCollectionType,
                    collectionSubtype: collection.assetCollectionSubtype
                )
            )
        }

        let smartAlbums = albums.filter { $0.collectionType == .smartAlbum }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let userAlbums = albums.filter { $0.collectionType == .album }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return smartAlbums + userAlbums
    }

    nonisolated static func makeFetchOptions(
        dateInterval: DateInterval?,
        mediaKind: ReviewMediaKind,
        oldestFirst: Bool = false,
        hidesFavorites: Bool = true
    ) -> PHFetchOptions {
        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: oldestFirst)]
        fetchOptions.includeHiddenAssets = false

        var predicates: [NSPredicate] = []

        predicates.append(mediaTypePredicate(for: mediaKind))

        if hidesFavorites {
            predicates.append(NSPredicate(format: "favorite == NO"))
        }

        if let interval = dateInterval {
            predicates.append(
                NSPredicate(
                    format: "creationDate >= %@ AND creationDate < %@",
                    interval.start as NSDate,
                    interval.end as NSDate
                )
            )
        }

        if !predicates.isEmpty {
            fetchOptions.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }

        return fetchOptions
    }

    private nonisolated static func mediaTypePredicate(for mediaKind: ReviewMediaKind) -> NSPredicate {
        switch mediaKind {
        case .photos:
            return NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videos:
            return NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        case .all:
            return NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
        }
    }

    // MARK: - Private Helpers

    private func fetchAssetCollection(identifier: String) -> PHAssetCollection? {
        let result = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [identifier], options: nil)
        return result.firstObject
    }

    private func dateIntervalForYear(_ year: Int) -> DateInterval? {
        var startComponents = DateComponents()
        startComponents.year = year
        startComponents.month = 1
        startComponents.day = 1

        var endComponents = DateComponents()
        endComponents.year = year + 1
        endComponents.month = 1
        endComponents.day = 1

        let calendar = Calendar.current
        guard let startDate = calendar.date(from: startComponents),
              let endDate = calendar.date(from: endComponents) else {
            return nil
        }

        return DateInterval(start: startDate, end: endDate)
    }

    private func dateIntervalForMonth(year: Int, month: Int) -> DateInterval? {
        var startComponents = DateComponents()
        startComponents.year = year
        startComponents.month = month
        startComponents.day = 1

        let calendar = Calendar.current
        guard let startDate = calendar.date(from: startComponents),
              let endDate = calendar.date(byAdding: .month, value: 1, to: startDate) else {
            return nil
        }

        return DateInterval(start: startDate, end: endDate)
    }

    // MARK: - View Controller Helpers

    private func activeViewController() -> UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .windows
            .first(where: \.isKeyWindow)
            .flatMap { topViewController(from: $0.rootViewController) }
    }

    private func topViewController(from viewController: UIViewController?) -> UIViewController? {
        if let navigationController = viewController as? UINavigationController {
            return topViewController(from: navigationController.visibleViewController)
        }

        if let tabBarController = viewController as? UITabBarController {
            return topViewController(from: tabBarController.selectedViewController)
        }

        if let presentedViewController = viewController?.presentedViewController {
            return topViewController(from: presentedViewController)
        }

        return viewController
    }
}
