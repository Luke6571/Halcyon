import AppKit
import CoreGraphics
import Foundation
import Photos

public final class PhotoKitLibrary: PhotoLibrary, @unchecked Sendable {
    private let imageManager = PHCachingImageManager()

    public init() {}

    private static func map(_ s: PHAuthorizationStatus) -> AuthStatus {
        switch s {
        case .authorized: .authorized
        case .limited: .limited
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    public func authorizationStatus() -> AuthStatus {
        Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    public func requestAuthorization() async -> AuthStatus {
        Self.map(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    public func assets(in range: DateRange, mediaTypes: Set<MediaType>) async throws -> [AssetInfo] {
        let status = authorizationStatus()
        guard status == .authorized || status == .limited else { throw LibraryError.notAuthorized }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "creationDate >= %@ AND creationDate < %@",
            range.start as NSDate, range.end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let fetched = PHAsset.fetchAssets(with: options)
        var result: [AssetInfo] = []
        fetched.enumerateObjects { asset, _, _ in
            let type = Self.mediaType(of: asset)
            guard mediaTypes.contains(type) else { return }
            result.append(Self.info(for: asset, type: type))
        }
        return result
    }

    private static func mediaType(of asset: PHAsset) -> MediaType {
        switch asset.mediaType {
        case .image: .image
        case .video: .video
        default: .other
        }
    }

    private static func info(for asset: PHAsset, type: MediaType) -> AssetInfo {
        let resources = PHAssetResource.assetResources(for: asset)
        let primary = resources.first { $0.type == .photo || $0.type == .video }
        let size = (primary?.value(forKey: "fileSize") as? NSNumber)?.int64Value
        let albums = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
        return AssetInfo(
            id: asset.localIdentifier,
            creationDate: asset.creationDate,
            modificationDate: asset.modificationDate,
            mediaType: type,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            fileSize: size,
            isFavorite: asset.isFavorite,
            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            isInUserAlbum: albums.count > 0)
    }

    private func fetchAsset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    public func thumbnail(for id: String, maxPixel: Int) async throws -> CGImage? {
        guard let asset = fetchAsset(id) else { throw LibraryError.unavailable(id: id) }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = false
        options.isSynchronous = false
        let target = CGSize(width: maxPixel, height: maxPixel)
        let manager = imageManager
        return await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
            manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { image, info in
                let info = info ?? [:]
                if (info[PHImageResultIsDegradedKey] as? Bool) == true { return }
                if info[PHImageErrorKey] != nil
                    || (info[PHImageCancelledKey] as? Bool) == true
                    || image == nil {
                    cont.resume(returning: nil)
                    return
                }
                var rect = CGRect(origin: .zero, size: image!.size)
                cont.resume(returning: image!.cgImage(forProposedRect: &rect, context: nil, hints: nil))
            }
        }
    }

    public func originalData(for id: String) async throws -> Data {
        guard let asset = fetchAsset(id) else { throw LibraryError.unavailable(id: id) }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .photo || $0.type == .video })
                ?? resources.first else { throw LibraryError.unavailable(id: id) }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            let collector = DataCollector()
            PHAssetResourceManager.default().requestData(for: resource, options: options) { chunk in
                collector.append(chunk)
            } completionHandler: { error in
                if let error { cont.resume(throwing: error) } else { cont.resume(returning: collector.data) }
            }
        }
    }

    public func delete(ids: [String]) async throws -> Set<String> {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var existing: [PHAsset] = []
        fetched.enumerateObjects { a, _, _ in existing.append(a) }
        guard !existing.isEmpty else { return [] }
        let deletedIds = Set(existing.map(\.localIdentifier))
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(existing as NSArray)
            }
        } catch let error as PHPhotosError where error.code == .userCancelled {
            throw LibraryError.userCancelled
        }
        return deletedIds
    }
}

/// Accumulates chunks delivered serially by PHAssetResourceManager.
private final class DataCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    func append(_ d: Data) { lock.lock(); buffer.append(d); lock.unlock() }
    var data: Data { lock.lock(); defer { lock.unlock() }; return buffer }
}
