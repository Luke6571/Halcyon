@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

public enum AuthStatus: Sendable { case authorized, limited, denied, notDetermined }

public enum LibraryError: Error, Sendable {
    case userCancelled
    case notAuthorized
    case unavailable(id: String)
}

public protocol PhotoLibrary: Sendable {
    func authorizationStatus() -> AuthStatus
    func requestAuthorization() async -> AuthStatus
    /// Sorted by creationDate ascending.
    func assets(in range: DateRange, mediaTypes: Set<MediaType>) async throws -> [AssetInfo]
    /// Current info for those ids that still exist; missing ids are omitted. Order unspecified.
    func assets(withIDs ids: [String]) async throws -> [AssetInfo]
    /// Tries a local preview first; downloads from iCloud only when `allowNetwork` is true.
    /// nil = unavailable (no usable preview, or asset no longer exists).
    func thumbnail(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage?
    /// For display: a sharp local image, else a sharp iCloud download (when `allowNetwork`),
    /// and only then a low-quality local preview. Unlike `thumbnail`, it prefers iCloud over a blurry local copy.
    func sharpPreview(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage?
    /// SHA-256 of the primary resource, hashed incrementally while streaming.
    /// May download from iCloud; cancelling the task cancels the download.
    func originalSHA256(for id: String) async throws -> Data
    /// A low-quality video for analysis. nil = unavailable (or iCloud-only without `allowNetwork`, or timed out);
    /// only cancellation throws.
    func lowQualityVideo(for id: String, allowNetwork: Bool, timeout: TimeInterval) async throws -> sending AVAsset?
    /// A full-quality player item for display; may download from iCloud.
    func playerItem(for id: String) async throws -> sending AVPlayerItem
    /// Returns ids actually deleted; throws `.userCancelled`.
    func delete(ids: [String]) async throws -> Set<String>
}

public extension PhotoLibrary {
    func sharpPreview(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage? {
        try await thumbnail(for: id, maxPixel: maxPixel, allowNetwork: allowNetwork)
    }

    func lowQualityVideo(for id: String, allowNetwork: Bool, timeout: TimeInterval) async throws -> sending AVAsset? { nil }
    func playerItem(for id: String) async throws -> sending AVPlayerItem { throw LibraryError.unavailable(id: id) }
}
