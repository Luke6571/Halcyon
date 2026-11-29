import Foundation
import AnalysisKit
import LibraryKit

public enum Recommender {
    public static func suggestions(for groups: [DuplicateGroup]) -> [Suggestion] {
        groups.flatMap(suggestions(in:))
    }

    private static func suggestions(in group: DuplicateGroup) -> [Suggestion] {
        guard let keeper = keeper(of: group.members) else { return [] }
        let keeperArea = area(keeper)
        return group.members.compactMap { member in
            guard member.id != keeper.id, !member.isFavorite else { return nil }
            var reason: String
            switch group.kind {
            case .exact:
                reason = "Exact duplicate of a photo you're keeping"
            case .near:
                reason = area(member) < keeperArea
                    ? "Near-duplicate · lower resolution than the kept copy"
                    : "Near-duplicate of a photo you're keeping"
            }
            if member.isInUserAlbum { reason += " · in an album" }
            return Suggestion(
                id: member.id, asset: member, groupID: group.id, keeperID: keeper.id,
                reason: reason, startsTicked: !member.isInUserAlbum)
        }
    }

    private static func area(_ a: AssetInfo) -> Int { a.pixelWidth * a.pixelHeight }

    /// Favorites first, then highest resolution, largest file, earliest date, lowest id.
    private static func keeper(of members: [AssetInfo]) -> AssetInfo? {
        let favorites = members.filter(\.isFavorite)
        let pool = favorites.isEmpty ? members : favorites
        return pool.min(by: isBetterKeeper)
    }

    private static func isBetterKeeper(_ a: AssetInfo, _ b: AssetInfo) -> Bool {
        if area(a) != area(b) { return area(a) > area(b) }
        if a.fileSize != b.fileSize {
            // nil sorts below any non-nil
            return (a.fileSize ?? -1) > (b.fileSize ?? -1)
        }
        if a.creationDate != b.creationDate {
            guard let da = a.creationDate else { return false }
            guard let db = b.creationDate else { return true }
            return da < db
        }
        return a.id < b.id
    }
}
