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
    /// nil = no local copy or asset no longer exists.
    func thumbnail(for id: String, maxPixel: Int) async throws -> CGImage?
    /// May download from iCloud.
    func originalData(for id: String) async throws -> Data
    /// Returns ids actually deleted; throws `.userCancelled`.
    func delete(ids: [String]) async throws -> Set<String>
}
