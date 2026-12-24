import SwiftUI

struct PhotoCardDisplay: View {
    let photo: Photo
    @ObservedObject var photoLibraryService: PhotoLibraryService
    var offset: CGSize = .zero
    var rotation: Double = 0
    var swipeProgress: CGFloat = 0
    var swipeDirection: SwipeDirection?

    @State private var fetchedFileSize: Int64?
    @State private var fullQualityPhoto: Photo?

    var body: some View {
        PhotoCard(
            photo: displayedPhoto,
            offset: offset,
            rotation: rotation,
            swipeProgress: swipeProgress,
            swipeDirection: swipeDirection,
            fileSizeOverride: fetchedFileSize
        )
        .task(id: photo.id) {
            fetchedFileSize = nil

            let size = await photoLibraryService.fetchFileSize(for: photo)
            guard !Task.isCancelled else { return }

            if let size {
                fetchedFileSize = size
            }
        }
        .task(id: photo.id) {
            fullQualityPhoto = nil
            guard photo.isPreviewDegraded else { return }

            let image = await photoLibraryService.fetchHighResolutionPreviewImage(for: photo)
            guard !Task.isCancelled, let image else { return }
            fullQualityPhoto = Photo(asset: photo.asset, image: image, fileSize: photo.fileSize)
        }
    }

    private var displayedPhoto: Photo {
        guard let fullQualityPhoto, fullQualityPhoto.id == photo.id else { return photo }
        return fullQualityPhoto
    }
}
