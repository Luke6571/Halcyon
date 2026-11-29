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
    /// nil = no local copy or asset no longer exists.
    func thumbnail(for id: String, maxPixel: Int) async throws -> CGImage?
    /// SHA-256 of the primary resource, hashed incrementally while streaming.
    /// May download from iCloud; cancelling the task cancels the download.
    func originalSHA256(for id: String) async throws -> Data
    /// Returns ids actually deleted; throws `.userCancelled`.
    func delete(ids: [String]) async throws -> Set<String>
}
