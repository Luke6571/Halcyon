import CoreGraphics
import CryptoKit
import Foundation
import LibraryKit

public enum FakeDeleteBehavior: Sendable { case succeed, cancel }

public actor FakePhotoLibrary: PhotoLibrary {
    private var store: [AssetInfo]
    private let thumbnails: [String: CGImage]
    private let originals: [String: Data]
    private let deleteBehavior: FakeDeleteBehavior
    private let authStatus: AuthStatus

    public private(set) var thumbnailRequests: [String: Int] = [:]
    public private(set) var originalRequests: [String: Int] = [:]

    public init(
        assets: [AssetInfo] = [],
        thumbnails: [String: CGImage] = [:],
        originals: [String: Data] = [:],
        deleteBehavior: FakeDeleteBehavior = .succeed,
        authStatus: AuthStatus = .authorized
    ) {
        self.store = assets
        self.thumbnails = thumbnails
        self.originals = originals
        self.deleteBehavior = deleteBehavior
        self.authStatus = authStatus
    }

    public nonisolated func authorizationStatus() -> AuthStatus { authStatus }

    public func requestAuthorization() async -> AuthStatus { authStatus }

    public func assets(in range: DateRange, mediaTypes: Set<MediaType>) async throws -> [AssetInfo] {
        store
            .filter { a in
                guard let d = a.creationDate else { return false }
                return range.contains(d) && mediaTypes.contains(a.mediaType)
            }
            .sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
    }

    public func thumbnail(for id: String, maxPixel: Int) async throws -> CGImage? {
        thumbnailRequests[id, default: 0] += 1
        return thumbnails[id]
    }

    public func originalSHA256(for id: String) async throws -> Data {
        originalRequests[id, default: 0] += 1
        guard let data = originals[id] else { throw LibraryError.unavailable(id: id) }
        return Data(SHA256.hash(data: data))
    }

    public func delete(ids: [String]) async throws -> Set<String> {
        if deleteBehavior == .cancel { throw LibraryError.userCancelled }
        let present = Set(store.map(\.id))
        let deleted = Set(ids).intersection(present)
        store.removeAll { deleted.contains($0.id) }
        return deleted
    }
}
