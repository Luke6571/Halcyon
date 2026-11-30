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
        suggestions(for: groups, quality: { _ in nil }, similarity: similarity)
    }

    public static func suggestions(
        for groups: [DuplicateGroup],
        quality: (String) -> QualitySignals?,
        similarity: (_ keeperID: String, _ memberID: String) -> NearSimilarity?
    ) -> [Suggestion] {
        groups.flatMap { suggestions(in: $0, quality: quality, similarity: similarity) }
    }

    private static func suggestions(
        in group: DuplicateGroup,
        quality rawQuality: (String) -> QualitySignals?,
        similarity: (_ keeperID: String, _ memberID: String) -> NearSimilarity?
    ) -> [Suggestion] {
        // Missing signals never change a keeper: if any member lacks them, use today's rule for the whole group.
        let complete = group.members.allSatisfy { rawQuality($0.id) != nil }
        func quality(_ id: String) -> QualitySignals? { complete ? rawQuality(id) : nil }
        guard let keeper = keeper(of: group, quality: quality, similarity: similarity) else { return [] }
        let keeperArea = area(keeper)
        return group.members.compactMap { member in
            guard member.id != keeper.id, !member.isFavorite else { return nil }
            var reason: String
            var autoTick = true
            let same = isSameShot(keeper, member, group: group, similarity: similarity)
            let detail = keeperDetail(keeper: quality(keeper.id), member: quality(member.id), sameShot: same)
            switch group.kind {
            case .exact:
                reason = "Exact duplicate of a photo you're keeping"
            case .near:
                guard let sim = similarity(keeper.id, member.id),
                      sim.distance <= Thresholds.nearDuplicateDistance else { return nil }
                if sim.distance <= Thresholds.autoTickDistance && sim.hamming <= Thresholds.autoTickHamming {
                    if let detail {
                        reason = "Near-duplicate · \(detail)"
                    } else {
                        reason = area(member) < keeperArea
                            ? "Near-duplicate · lower resolution than the kept copy"
                            : "Near-duplicate of a photo you're keeping"
                    }
                } else {
                    reason = detail.map { "Similar shot · \($0)" } ?? "Similar to a photo you're keeping"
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

    private typealias T = QualityThresholds

    private enum QualityStep { case eyes, faces, sharpness, exposure, aesthetics }

    /// First quality step (2-6) that decides between two photos; `aBetter` says which side wins.
    /// Nil when either side lacks signals or no step is decisive.
    private static func qualityVerdict(
        _ a: QualitySignals?, _ b: QualitySignals?, sameShot: Bool
    ) -> (aBetter: Bool, step: QualityStep)? {
        guard let a, let b else { return nil }
        if a.eyesClosedCount != b.eyesClosedCount {
            return (a.eyesClosedCount < b.eyesClosedCount, .eyes)
        }
        if let fa = a.faceQuality, let fb = b.faceQuality, abs(fa - fb) > T.faceQualityMargin {
            return (fa > fb, .faces)
        }
        if a.sharpness > 0, a.sharpness >= b.sharpness * T.sharpnessRatio { return (true, .sharpness) }
        if b.sharpness > 0, b.sharpness >= a.sharpness * T.sharpnessRatio { return (false, .sharpness) }
        let ba = a.darkFraction + a.brightFraction, bb = b.darkFraction + b.brightFraction
        if abs(ba - bb) > T.exposureMargin { return (ba < bb, .exposure) }
        // Aesthetics is unstable under re-encoding, so it never decides between copies of the same shot.
        if !sameShot, let xa = a.aesthetics, let xb = b.aesthetics, abs(xa - xb) > T.aestheticsMargin {
            return (xa > xb, .aesthetics)
        }
        return nil
    }

    /// Why the keeper beats this member on quality, or nil when no quality step favours the keeper.
    private static func keeperDetail(keeper: QualitySignals?, member: QualitySignals?, sameShot: Bool) -> String? {
        guard let v = qualityVerdict(keeper, member, sameShot: sameShot), v.aBetter, let member else { return nil }
        switch v.step {
        case .eyes: return "eyes closed — the kept shot has eyes open"
        case .faces: return "faces look better in the kept shot"
        case .sharpness: return "blurrier than the kept shot"
        case .exposure:
            return member.darkFraction > member.brightFraction
                ? "darker than the kept shot" : "more washed out than the kept shot"
        case .aesthetics: return "lower quality than the kept shot"
        }
    }

    private static func isSameShot(
        _ a: AssetInfo, _ b: AssetInfo, group: DuplicateGroup,
        similarity: (String, String) -> NearSimilarity?
    ) -> Bool {
        if group.kind == .exact { return true }
        guard let s = similarity(a.id, b.id) else { return false } // a = current best, b = candidate
        return s.distance <= Thresholds.autoTickDistance && s.hamming <= Thresholds.autoTickHamming
    }

    /// Favourites pool first, then a deterministic tournament in group order.
    private static func keeper(
        of group: DuplicateGroup,
        quality: (String) -> QualitySignals?,
        similarity: (String, String) -> NearSimilarity?
    ) -> AssetInfo? {
        let members = group.members
        let favorites = members.filter(\.isFavorite)
        let pool = favorites.isEmpty ? members : favorites
        guard var best = pool.first else { return nil }
        for c in pool.dropFirst() {
            // 1. Downscale: a clearly larger copy of the same shot wins.
            let ac = Double(area(c)), ab = Double(area(best))
            let same = isSameShot(best, c, group: group, similarity: similarity)
            if same {
                if ac >= ab * T.downscaleAreaRatio { best = c; continue }
                if ab >= ac * T.downscaleAreaRatio { continue }
            }
            // 2-6. Quality signals with margins.
            if let v = qualityVerdict(quality(c.id), quality(best.id), sameShot: same) {
                if v.aBetter { best = c }
                continue
            }
            if isBetterKeeper(c, best) { best = c }
        }
        return best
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
