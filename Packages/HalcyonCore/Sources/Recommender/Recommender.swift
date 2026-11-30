import Foundation
import AnalysisKit
import LibraryKit

public enum Recommender {
    /// Groups are candidate clusters (near groups may be chained transitively), so each near
    /// member is judged by its *direct* `similarity` to the keeper: beyond
    /// `Thresholds.nearDuplicateDistance` (or not comparable) it is not suggested; within the
    /// tight auto-tick bounds it starts ticked; otherwise it is suggested unticked.
    public static func suggestions(
        for groups: [DuplicateGroup],
        similarity: (_ keeperID: String, _ memberID: String) -> NearSimilarity?
    ) -> [Suggestion] {
        groups.flatMap { suggestions(in: $0, similarity: similarity) }
    }

    private static func suggestions(
        in group: DuplicateGroup,
        similarity: (_ keeperID: String, _ memberID: String) -> NearSimilarity?
    ) -> [Suggestion] {
        guard let keeper = keeper(of: group.members) else { return [] }
        let keeperArea = area(keeper)
        return group.members.compactMap { member in
            guard member.id != keeper.id, !member.isFavorite else { return nil }
            var reason: String
            var autoTick = true
            switch group.kind {
            case .exact:
                reason = "Exact duplicate of a photo you're keeping"
            case .near:
                guard let sim = similarity(keeper.id, member.id),
                      sim.distance <= Thresholds.nearDuplicateDistance else { return nil }
                if sim.distance <= Thresholds.autoTickDistance && sim.hamming <= Thresholds.autoTickHamming {
                    reason = area(member) < keeperArea
                        ? "Near-duplicate · lower resolution than the kept copy"
                        : "Near-duplicate of a photo you're keeping"
                } else {
                    reason = "Similar to a photo you're keeping"
                    autoTick = false
                }
            }
            if member.isInUserAlbum { reason += " · in an album" }
            return Suggestion(
                id: member.id, asset: member, groupID: group.id, keeperID: keeper.id,
                reason: reason, startsTicked: autoTick && !member.isInUserAlbum,
                kind: group.kind == .exact ? .exactDuplicate : .nearDuplicate)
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
