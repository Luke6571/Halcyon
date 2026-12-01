@preconcurrency import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import LibraryKit

public enum FakeDeleteBehavior: Sendable { case succeed, cancel, suspend, fail }

public actor FakePhotoLibrary: PhotoLibrary {
    private var store: [AssetInfo]
    private let thumbnails: [String: CGImage]
    private let networkOnlyThumbnails: [String: CGImage]
    private let originals: [String: Data]
    private let deleteBehavior: FakeDeleteBehavior
    private let authStatus: AuthStatus
    private let videos: [String: URL]
    private let iCloudOnlyVideos: Set<String>

    public private(set) var thumbnailRequests: [String: Int] = [:]
    /// Requests that were served (or would need) the network path.
    public private(set) var networkThumbnailRequests: [String: Int] = [:]
    public private(set) var videoRequests: [String: Int] = [:]
    public private(set) var originalRequests: [String: Int] = [:]
    /// The ids passed to each `delete(ids:)` call, in order.
    public private(set) var deleteRequests: [[String]] = []

    private var deleteGateOpen = false
    private var fetchByIDFails = false
    private var deleteWaiter: CheckedContinuation<Void, Never>?

    public init(
        assets: [AssetInfo] = [],
        thumbnails: [String: CGImage] = [:],
        networkOnlyThumbnails: [String: CGImage] = [:],
        originals: [String: Data] = [:],
        deleteBehavior: FakeDeleteBehavior = .succeed,
        authStatus: AuthStatus = .authorized,
        videos: [String: URL] = [:],
        iCloudOnlyVideos: Set<String> = []
    ) {
        self.store = assets
        self.thumbnails = thumbnails
        self.networkOnlyThumbnails = networkOnlyThumbnails
        self.originals = originals
        self.deleteBehavior = deleteBehavior
        self.authStatus = authStatus
        self.videos = videos
        self.iCloudOnlyVideos = iCloudOnlyVideos
    }

    public nonisolated func authorizationStatus() -> AuthStatus { authStatus }

    public func requestAuthorization() async -> AuthStatus { authStatus }

    /// Like PhotoKitLibrary, refuses to enumerate without full access.
    public func assets(in range: DateRange, mediaTypes: Set<MediaType>) async throws -> [AssetInfo] {
        guard authStatus == .authorized else { throw LibraryError.notAuthorized }
        return store
            .filter { a in
                guard let d = a.creationDate else { return false }
                return range.contains(d) && mediaTypes.contains(a.mediaType)
            }
            .sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
    }

    public func assets(withIDs ids: [String]) async throws -> [AssetInfo] {
        guard authStatus == .authorized, !fetchByIDFails else { throw LibraryError.notAuthorized }
        let wanted = Set(ids)
        return store.filter { wanted.contains($0.id) }
    }

    /// Test hook: makes `assets(withIDs:)` throw.
    public func setFetchByIDFails(_ fails: Bool) { fetchByIDFails = fails }

    /// Test hook: replaces the stored asset with the same id (e.g. it was favorited meanwhile).
    public func replace(_ asset: AssetInfo) {
        if let i = store.firstIndex(where: { $0.id == asset.id }) { store[i] = asset }
    }

    public func thumbnail(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage? {
        thumbnailRequests[id, default: 0] += 1
        if let local = thumbnails[id] { return local }
        guard allowNetwork else { return nil }
        networkThumbnailRequests[id, default: 0] += 1
        return networkOnlyThumbnails[id]
    }

    public func lowQualityVideo(for id: String, allowNetwork: Bool, timeout: TimeInterval) async throws -> sending AVAsset? {
        videoRequests[id, default: 0] += 1
        guard let url = videos[id] else { return nil }
        guard allowNetwork || !iCloudOnlyVideos.contains(id) else { return nil }
        return AVURLAsset(url: url)
    }

    public func playerItem(for id: String) async throws -> sending AVPlayerItem {
        guard let url = videos[id] else { throw LibraryError.unavailable(id: id) }
        return AVPlayerItem(url: url)
    }

    public func originalSHA256(for id: String) async throws -> Data {
        originalRequests[id, default: 0] += 1
        guard let data = originals[id] else { throw LibraryError.unavailable(id: id) }
        return Data(SHA256.hash(data: data))
    }

    /// Test hook: releases a `.suspend` delete (now or when it arrives).
    public func releaseDelete() {
        deleteGateOpen = true
        deleteWaiter?.resume()
        deleteWaiter = nil
    }

    public func delete(ids: [String]) async throws -> Set<String> {
        deleteRequests.append(ids)
        if deleteBehavior == .suspend, !deleteGateOpen {
            await withCheckedContinuation { deleteWaiter = $0 }
        }
        if deleteBehavior == .cancel { throw LibraryError.userCancelled }
        if deleteBehavior == .fail { throw LibraryError.notAuthorized }
        let present = Set(store.map(\.id))
        let deleted = Set(ids).intersection(present)
        store.removeAll { deleted.contains($0.id) }
        return deleted
    }
}
