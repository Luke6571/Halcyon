import Foundation
import LibraryKit

public enum LearnedSuggester {
    private typealias T = LearningThresholds

    private static func percent(_ p: Double) -> Int { Int((p * 100).rounded()) }

    /// Photos the single model thinks you'd remove. Favourites, excluded and protected photos are skipped.
    /// Each suggestion has its own group and no keeper.
    public static func suggestions(
        for assets: [AssetInfo], pRemove: (String) -> Double?, qualified: Bool,
        protected: Set<String>, excluding: Set<String>
    ) -> [Suggestion] {
        assets.compactMap { asset in
            guard !asset.isFavorite, !excluding.contains(asset.id), !protected.contains(asset.id),
                  let p = pRemove(asset.id), p >= T.maybe else { return nil }
            let ticked = p >= T.tick && qualified && !asset.isInUserAlbum
            var reason = ticked
                ? "You usually remove photos like this (\(percent(p))%)"
                : "Might be one you'd remove (\(percent(p))%)"
            if asset.isInUserAlbum { reason += " · in an album" }
            return Suggestion(id: asset.id, asset: asset, groupID: UUID(), keeperID: nil, reason: reason,
                              startsTicked: ticked, kind: .learned)
        }
    }

    /// Promotes Maybe clutter you usually remove and demotes ticked clutter you usually keep (only when qualified).
    /// Protected and album photos are never promoted; non-clutter suggestions pass through unchanged.
    public static func adjust(
        _ clutter: [Suggestion], pRemove: (String) -> Double?, qualified: Bool, protected: Set<String>
    ) -> [Suggestion] {
        guard qualified else { return clutter }
        return clutter.map { s in
            guard case .clutter = s.kind, let p = pRemove(s.id) else { return s }
            if !s.startsTicked, p >= T.tick, !s.asset.isInUserAlbum, !protected.contains(s.id) {
                return s.with(startsTicked: true, reason: s.reason + " · you usually remove these")
            }
            if s.startsTicked, p <= T.demote {
                let habitSuffix = " · you usually remove these"
                let base = s.reason.hasSuffix(habitSuffix) ? String(s.reason.dropLast(habitSuffix.count)) : s.reason
                return s.with(startsTicked: false, reason: base + " · you often keep photos like this")
            }
            return s
        }
    }
}

private extension Suggestion {
    func with(startsTicked: Bool, reason: String) -> Suggestion {
        Suggestion(id: id, asset: asset, groupID: groupID, keeperID: keeperID, reason: reason,
                   startsTicked: startsTicked, kind: kind)
    }
}
