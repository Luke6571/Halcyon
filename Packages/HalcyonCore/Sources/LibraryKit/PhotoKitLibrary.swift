import AppKit
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import Photos
import os

public final class PhotoKitLibrary: PhotoLibrary, @unchecked Sendable {
    /// Upper bound on a single iCloud preview download before the photo counts as unavailable.
    public static let networkPreviewTimeout: Double = 20

    private let imageManager = PHCachingImageManager()
    private static let log = Logger(subsystem: "com.halcyon.app", category: "library")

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
        // Limited access would silently hide most of the library, so it is not enough.
        guard authorizationStatus() == .authorized else { throw LibraryError.notAuthorized }
        let start = range.start as NSDate, end = range.end as NSDate
        return try await Self.offPool { flag in
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start, end)
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let fetched = PHAsset.fetchAssets(with: options)
            return try Self.infos(from: fetched, mediaTypes: mediaTypes,
                                  albumMembers: try Self.userAlbumMemberIDs(flag), flag)
        }
    }

    public func assets(withIDs ids: [String]) async throws -> [AssetInfo] {
        guard authorizationStatus() == .authorized else { throw LibraryError.notAuthorized }
        guard !ids.isEmpty else { return [] }
        return try await Self.offPool { flag in
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            return try Self.infos(from: fetched, mediaTypes: [.image, .video, .other],
                                  albumMembers: try Self.userAlbumMemberIDs(flag), flag)
        }
    }

    /// Queue for listing the library: reading each asset's resources blocks, so it must never run on Swift's
    /// cooperative thread pool. Concurrent, so a small lookup (Train) never waits behind a full listing.
    private static let listingQueue = DispatchQueue(label: "halcyon.library.listing", qos: .userInitiated,
                                                    attributes: .concurrent)

    /// Runs `work` on `listingQueue`. Cancelling the calling task sets the flag that `work` polls.
    private static func offPool<T: Sendable>(_ work: @escaping @Sendable (CancelFlag) throws -> T) async throws -> T {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                listingQueue.async {
                    continuation.resume(with: Result { try work(flag) })
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    /// Maps a fetch result to `AssetInfo`, checking for cancellation before each asset.
    private static func infos(
        from fetched: PHFetchResult<PHAsset>, mediaTypes: Set<MediaType>, albumMembers: Set<String>,
        _ flag: CancelFlag
    ) throws -> [AssetInfo] {
        var result: [AssetInfo] = []
        var cancelled = false
        fetched.enumerateObjects { asset, index, stop in
            if flag.isCancelled { cancelled = true; stop.pointee = true; return }
            let type = mediaType(of: asset)
            guard mediaTypes.contains(type) else { return }
            result.append(info(for: asset, type: type, inUserAlbum: albumMembers.contains(asset.localIdentifier)))
        }
        if cancelled || flag.isCancelled { throw CancellationError() }
        return result
    }

    /// Local identifiers of every asset in a user-created album, built once per fetch
    /// instead of one collection query per asset.
    private static func userAlbumMemberIDs(_ flag: CancelFlag) throws -> Set<String> {
        var ids = Set<String>()
        var cancelled = false
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        albums.enumerateObjects { album, _, stop in
            if flag.isCancelled { cancelled = true; stop.pointee = true; return }
            PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, innerStop in
                if flag.isCancelled { cancelled = true; innerStop.pointee = true; return }
                ids.insert(asset.localIdentifier)
            }
            if cancelled { stop.pointee = true }
        }
        if cancelled { throw CancellationError() }
        return ids
    }

    private static func mediaType(of asset: PHAsset) -> MediaType {
        switch asset.mediaType {
        case .image: .image
        case .video: .video
        default: .other
        }
    }

    private static func info(for asset: PHAsset, type: MediaType, inUserAlbum: Bool) -> AssetInfo {
        let resources = PHAssetResource.assetResources(for: asset)
        let types = resources.map(\.type)
        let size = primaryResourceIndex(types, for: type).flatMap { fileSize(of: resources[$0]) }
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
            isInUserAlbum: inUserAlbum,
            hasAdjustments: hasAdjustments(types),
            duration: type == .video ? asset.duration : nil,
            isScreenRecording: asset.mediaSubtypes.contains(.videoScreenRecording))
    }

    /// The resource that holds what the user sees: the edited render when present, else the original.
    /// No fallback to unrelated resource types (paired video, adjustment data, ...).
    static func primaryResourceIndex(_ types: [PHAssetResourceType], for mediaType: MediaType) -> Int? {
        let preference: [PHAssetResourceType] = switch mediaType {
        case .image: [.fullSizePhoto, .photo]
        case .video: [.fullSizeVideo, .video]
        case .other: []
        }
        for wanted in preference {
            if let i = types.firstIndex(of: wanted) { return i }
        }
        return nil
    }

    static func hasAdjustments(_ types: [PHAssetResourceType]) -> Bool {
        types.contains { $0 == .fullSizePhoto || $0 == .fullSizeVideo || $0 == .adjustmentData }
    }

    /// `fileSize` is not public API; read it only when the resource actually exposes it.
    private static func fileSize(of resource: PHAssetResource) -> Int64? {
        guard resource.responds(to: NSSelectorFromString("fileSize")) else { return nil }
        return (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value
    }

    private func fetchAsset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    public func thumbnail(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage? {
        guard let asset = fetchAsset(id) else { return nil }
        let target = CGSize(width: maxPixel, height: maxPixel)
        // (a) local high quality, (b) any local image incl. degraded, (c) iCloud if allowed.
        if let image = try await requestImage(asset, target, mode: .highQualityFormat, network: false) { return image }
        if let image = try await requestImage(asset, target, mode: .opportunistic, network: false, acceptDegraded: true,
                                              resize: .fast) { return image }
        guard allowNetwork else { return nil }
        return try await requestImage(asset, target, mode: .highQualityFormat, network: true,
                                      timeout: Self.networkPreviewTimeout)
    }

    public func sharpPreview(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage? {
        guard let asset = fetchAsset(id) else { return nil }
        let target = CGSize(width: maxPixel, height: maxPixel)
        // (a) local high quality, (b) iCloud high quality if allowed, (c) any local image incl. degraded.
        if let image = try await requestImage(asset, target, mode: .highQualityFormat, network: false) { return image }
        if allowNetwork, let image = try await requestImage(asset, target, mode: .highQualityFormat, network: true,
                                                             timeout: Self.networkPreviewTimeout) { return image }
        return try await requestImage(asset, target, mode: .opportunistic, network: false, acceptDegraded: true,
                                      resize: .fast)
    }

    /// One cancellable PhotoKit image request; its continuation resumes exactly once,
    /// even if PhotoKit never calls back after cancellation.
    private func requestImage(
        _ asset: PHAsset, _ target: CGSize, mode: PHImageRequestOptionsDeliveryMode, network: Bool,
        acceptDegraded: Bool = false, resize: PHImageRequestOptionsResizeMode = .exact,
        timeout: Double? = nil
    ) async throws -> CGImage? {
        try Task.checkCancellation()
        let options = PHImageRequestOptions()
        options.deliveryMode = mode
        options.resizeMode = resize
        options.isNetworkAccessAllowed = network
        options.isSynchronous = false
        let manager = imageManager
        let request = ImageRequest { manager.cancelImageRequest($0) }
        let operation: () async -> CGImage? = {
          await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
                guard request.attach({ cont.resume(returning: $0) }) else { return }
                let id = manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { image, info in
                    let info = info ?? [:]
                    let degraded = (info[PHImageResultIsDegradedKey] as? Bool) == true
                    let failed = info[PHImageErrorKey] != nil || (info[PHImageCancelledKey] as? Bool) == true
                    if failed { request.deliver(nil); return }
                    // Degraded images are ignored unless accepted; a nil image waits for the next callback
                    // (or fails when the final callback arrives).
                    if degraded && (!acceptDegraded || image == nil) { return }
                    guard let image else { request.deliver(nil); return }
                    var rect = CGRect(origin: .zero, size: image.size)
                    let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
                    request.deliver(cg, stopRequest: degraded)
                }
                request.started(id)
            }
          } onCancel: {
            request.cancel()
          }
        }
        let image: CGImage?
        if let timeout {
            image = await Self.race(timeout: timeout, operation: operation, onTimeout: { request.cancel() })
        } else {
            image = await operation()
        }
        try Task.checkCancellation()
        return image
    }

    /// Runs `operation`; if it has not finished after `timeout` seconds, calls `onTimeout`, which must make
    /// the operation finish (e.g. `ImageRequest.cancel()` resumes nil). The timer suspends, never blocks.
    static func race<T: Sendable>(
        timeout: Double, operation: () async -> T?, onTimeout: @escaping @Sendable () -> Void
    ) async -> T? {
        let timer = Task {
            try await Task.sleep(for: .seconds(timeout))
            onTimeout()
        }
        defer { timer.cancel() }
        return await operation()
    }

    public func lowQualityVideo(for id: String, allowNetwork: Bool, timeout: TimeInterval) async throws -> sending AVAsset? {
        try Task.checkCancellation()
        guard let asset = fetchAsset(id), asset.mediaType == .video else { return nil }
        let options = PHVideoRequestOptions()
        options.deliveryMode = .fastFormat
        options.isNetworkAccessAllowed = allowNetwork
        let manager = imageManager
        let request = VideoRequest { manager.cancelImageRequest($0) }
        let operation: () async -> UncheckedAVAsset? = {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<UncheckedAVAsset?, Never>) in
                    guard request.attach({ cont.resume(returning: $0.map(UncheckedAVAsset.init)) }) else { return }
                    let requestID = manager.requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                        let failed = info?[PHImageErrorKey] != nil || (info?[PHImageCancelledKey] as? Bool) == true
                        request.deliver(failed ? nil : avAsset.map(UncheckedAVAsset.init)?.asset)
                    }
                    request.started(requestID)
                }
            } onCancel: {
                request.cancel()
            }
        }
        let result = await Self.race(timeout: timeout, operation: operation, onTimeout: { request.cancel() })
        try Task.checkCancellation()
        return result?.asset
    }

    public func playerItem(for id: String) async throws -> sending AVPlayerItem {
        try Task.checkCancellation()
        guard let asset = fetchAsset(id), asset.mediaType == .video else { throw LibraryError.unavailable(id: id) }
        let options = PHVideoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        let manager = imageManager
        let request = VideoRequest { manager.cancelImageRequest($0) }
        let item: AVPlayerItem? = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<AVPlayerItem?, Never>) in
                guard request.attachItem({ cont.resume(returning: $0) }) else { return }
                let requestID = manager.requestPlayerItem(forVideo: asset, options: options) { item, info in
                    let failed = info?[PHImageErrorKey] != nil || (info?[PHImageCancelledKey] as? Bool) == true
                    request.deliverItem(failed ? nil : item.map(UncheckedItem.init)?.item)
                }
                request.started(requestID)
            }
        } onCancel: {
            request.cancel()
        }
        try Task.checkCancellation()
        guard let item else { throw LibraryError.unavailable(id: id) }
        return item
    }

    public func originalSHA256(for id: String) async throws -> Data {
        try Task.checkCancellation()
        guard let asset = fetchAsset(id) else { throw LibraryError.unavailable(id: id) }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let index = Self.primaryResourceIndex(resources.map(\.type), for: Self.mediaType(of: asset))
        else { throw LibraryError.unavailable(id: id) }
        let resource = resources[index]
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let request = HashingRequest { PHAssetResourceManager.default().cancelDataRequest($0) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                guard request.attach({ cont.resume(with: $0) }) else { return }
                let requestID = PHAssetResourceManager.default().requestData(for: resource, options: options) { chunk in
                    request.update(chunk)
                } completionHandler: { error in
                    request.complete(error: error)
                }
                request.started(requestID)
            }
        } onCancel: {
            request.cancel()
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
        } catch {
            if Self.isUserCancellation(error) { throw LibraryError.userCancelled }
            let ns = error as NSError
            Self.log.error("Delete failed: domain=\(ns.domain, privacy: .public) code=\(ns.code, privacy: .public)")
            throw error
        }
        return deletedIds
    }

    /// The system delete confirmation reports Cancel as either a Photos or a Cocoa cancellation.
    static func isUserCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        return (ns.domain == PHPhotosErrorDomain && ns.code == PHPhotosError.userCancelled.rawValue)
            || (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
    }
}

/// Hashes chunks delivered by PHAssetResourceManager without buffering the whole resource.
/// Claim-once: `cancel()` or completion resumes the continuation exactly once; later chunks and
/// completions are ignored, so a task never hangs if PhotoKit stays silent after cancellation.
final class HashingRequest: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelRequest: @Sendable (Int32) -> Void
    private var hasher = SHA256()
    private var requestID: Int32?
    private var resume: (@Sendable (Result<Data, Error>) -> Void)?
    private var cancelled = false
    private var resumed = false

    init(cancelRequest: @escaping @Sendable (Int32) -> Void) { self.cancelRequest = cancelRequest }

    /// Installs the resume closure. False (and it resumes with CancellationError) if already cancelled.
    func attach(_ resume: @escaping @Sendable (Result<Data, Error>) -> Void) -> Bool {
        let alreadyCancelled = lock.withLock { () -> Bool in
            if cancelled { resumed = true; return true }
            self.resume = resume
            return false
        }
        if alreadyCancelled { resume(.failure(CancellationError())) }
        return !alreadyCancelled
    }

    func update(_ chunk: Data) {
        lock.withLock { if !resumed { hasher.update(data: chunk) } }
    }

    /// Completion callback: resumes with the digest or the error, unless already claimed.
    func complete(error: Error?) {
        let (fn, result) = lock.withLock { () -> ((@Sendable (Result<Data, Error>) -> Void)?, Result<Data, Error>) in
            if resumed { return (nil, .failure(CancellationError())) }
            resumed = true
            let result: Result<Data, Error> = error.map { .failure($0) } ?? .success(Data(hasher.finalize()))
            return (resume, result)
        }
        fn?(result)
    }

    func started(_ id: Int32) {
        let stopNow = lock.withLock { () -> Bool in requestID = id; return cancelled || resumed }
        if stopNow { cancelRequest(id) }
    }

    func cancel() {
        let (fn, id) = lock.withLock { () -> ((@Sendable (Result<Data, Error>) -> Void)?, Int32?) in
            cancelled = true
            if resumed { return (nil, requestID) }
            resumed = true
            return (resume, requestID)
        }
        fn?(.failure(CancellationError()))
        if let id { cancelRequest(id) }
    }
}

/// Tracks one image request: guards single resumption and resumes with nil itself on cancel,
/// so a task never hangs if PhotoKit stays silent after `cancelImageRequest`.
final class ImageRequest: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelRequest: @Sendable (Int32) -> Void
    private var requestID: Int32?
    private var resume: (@Sendable (CGImage?) -> Void)?
    private var cancelled = false
    private var resumed = false

    init(cancelRequest: @escaping @Sendable (Int32) -> Void) { self.cancelRequest = cancelRequest }

    /// Installs the resume closure. False (and it resumes nil) if already cancelled: do not start the request.
    func attach(_ resume: @escaping @Sendable (CGImage?) -> Void) -> Bool {
        let alreadyCancelled = lock.withLock { () -> Bool in
            if cancelled { resumed = true; return true }
            self.resume = resume
            return false
        }
        if alreadyCancelled { resume(nil) }
        return !alreadyCancelled
    }

    /// Resumes with `image` unless something already resumed. `stopRequest` also cancels the underlying request.
    func deliver(_ image: CGImage?, stopRequest: Bool = false) {
        let (fn, id) = lock.withLock { () -> ((@Sendable (CGImage?) -> Void)?, Int32?) in
            if resumed { return (nil, nil) }
            resumed = true
            return (resume, requestID)
        }
        fn?(image)
        if stopRequest, let id { cancelRequest(id) }
    }

    func started(_ id: Int32) {
        let stopNow = lock.withLock { () -> Bool in requestID = id; return cancelled || resumed }
        if stopNow { cancelRequest(id) }
    }

    func cancel() {
        let (fn, id) = lock.withLock { () -> ((@Sendable (CGImage?) -> Void)?, Int32?) in
            cancelled = true
            if resumed { return (nil, requestID) }
            resumed = true
            return (resume, requestID)
        }
        fn?(nil)
        if let id { cancelRequest(id) }
    }
}

/// PhotoKit hands AVFoundation objects to a @Sendable callback; they are only passed straight through.
private struct UncheckedAVAsset: @unchecked Sendable { let asset: AVAsset }
private struct UncheckedItem: @unchecked Sendable { let item: AVPlayerItem }

/// One cancellable PhotoKit video request (asset or player item): single resumption, resumes nil on cancel.
final class VideoRequest: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelRequest: @Sendable (Int32) -> Void
    private var requestID: Int32?
    private var resumeAsset: (@Sendable (AVAsset?) -> Void)?
    private var resumeItem: (@Sendable (AVPlayerItem?) -> Void)?
    private var cancelled = false
    private var resumed = false

    init(cancelRequest: @escaping @Sendable (Int32) -> Void) { self.cancelRequest = cancelRequest }

    func attach(_ resume: @escaping @Sendable (AVAsset?) -> Void) -> Bool {
        let already = lock.withLock { () -> Bool in
            if cancelled { resumed = true; return true }
            resumeAsset = resume
            return false
        }
        if already { resume(nil) }
        return !already
    }

    func attachItem(_ resume: @escaping @Sendable (AVPlayerItem?) -> Void) -> Bool {
        let already = lock.withLock { () -> Bool in
            if cancelled { resumed = true; return true }
            resumeItem = resume
            return false
        }
        if already { resume(nil) }
        return !already
    }

    func deliver(_ asset: AVAsset?) {
        let fn = lock.withLock { () -> (@Sendable (AVAsset?) -> Void)? in
            if resumed { return nil }
            resumed = true
            return resumeAsset
        }
        fn?(asset)
    }

    func deliverItem(_ item: AVPlayerItem?) {
        let fn = lock.withLock { () -> (@Sendable (AVPlayerItem?) -> Void)? in
            if resumed { return nil }
            resumed = true
            return resumeItem
        }
        fn?(item)
    }

    func started(_ id: Int32) {
        let stopNow = lock.withLock { () -> Bool in requestID = id; return cancelled || resumed }
        if stopNow { cancelRequest(id) }
    }

    func cancel() {
        let (a, i, id) = lock.withLock { () -> ((@Sendable (AVAsset?) -> Void)?, (@Sendable (AVPlayerItem?) -> Void)?, Int32?) in
            cancelled = true
            if resumed { return (nil, nil, requestID) }
            resumed = true
            return (resumeAsset, resumeItem, requestID)
        }
        a?(nil)
        i?(nil)
        if let id { cancelRequest(id) }
    }
}

/// Set from a task's cancellation handler; polled by blocking work running on a dispatch queue.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}
