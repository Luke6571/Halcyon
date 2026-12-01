import Foundation

/// "You usually remove these": categories the user has consistently removed become ticked.
public enum HabitRule {
    public static let minRemoved = 8
    public static let maxKeepRatio = 0.2

    /// Categories with at least 8 removes and kept / (kept + removed) <= 0.2. Labels without a category count for nothing.
    public static func habits(_ labels: [(category: SemanticCategory?, isRemove: Bool)]) -> Set<SemanticCategory> {
        var removed: [SemanticCategory: Int] = [:], kept: [SemanticCategory: Int] = [:]
        for l in labels {
            guard let c = l.category else { continue }
            if l.isRemove { removed[c, default: 0] += 1 } else { kept[c, default: 0] += 1 }
        }
        return Set(removed.compactMap { c, r in
            let k = kept[c] ?? 0
            return r >= minRemoved && Double(k) / Double(k + r) <= maxKeepRatio ? c : nil
        })
    }

    /// Ticks Maybe semantic clutter of a habit category, unless it is a favourite, in an album, a protected keep,
    /// or a screen photo with faces. Run this before `LearnedSuggester.adjust` so a learned demotion has the last word.
    public static func apply(
        _ clutter: [Suggestion], categoryOf: (String) -> SemanticCategory?, habits: Set<SemanticCategory>,
        protected: Set<String>, hasFaces: (String) -> Bool
    ) -> [Suggestion] {
        guard !habits.isEmpty else { return clutter }
        return clutter.map { s in
            guard case .clutter(let kind) = s.kind, !s.startsTicked, !s.asset.isFavorite, !s.asset.isInUserAlbum,
                  !protected.contains(s.id), let c = categoryOf(s.id), habits.contains(c),
                  kind.rawValue == c.rawValue, !(c == .screen && hasFaces(s.id)) else { return s }
            return Suggestion(id: s.id, asset: s.asset, groupID: s.groupID, keeperID: s.keeperID,
                              reason: s.reason + " · you usually remove these", startsTicked: true, kind: s.kind)
        }
    }
}
