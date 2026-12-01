import AnalysisKit
import Foundation
import LibraryKit
import Recommender

/// Video suggestion rules; the first rule that matches a video wins. Favourites are never suggested (and are
/// always the keeper of a group); album videos are never ticked and get " · in an album".
public enum VideoRecommender {
    private typealias T = VideoThresholds

    public static func suggestions(
        for videos: [AssetInfo], signals: (String) -> VideoSignals?
    ) -> (suggestions: [Suggestion], keepers: [String: AssetInfo]) {
        let videos = videos.sorted { $0.id < $1.id }
        var sig: [String: VideoSignals] = [:]
        for v in videos { if let s = signals(v.id) { sig[v.id] = s } }
        var out: [Suggestion] = []
        var keepers: [String: AssetInfo] = [:]
        var consumed = Set<String>()

        func emit(_ a: AssetInfo, keeper: AssetInfo?, group: UUID, reason: String, ticked: Bool, kind: VideoKind) {
            let album = a.isInUserAlbum
            out.append(Suggestion(id: a.id, asset: a, groupID: group, keeperID: keeper?.id,
                                  reason: album ? reason + " · in an album" : reason,
                                  startsTicked: ticked && !album, kind: .video(kind)))
            if let keeper { keepers[keeper.id] = keeper }
        }

        // 1. Exact duplicates.
        let cands = videos.filter { sig[$0.id] != nil }
        var uf = UnionFind(count: cands.count)
        for i in cands.indices {
            for j in cands.indices where j > i && isExactCandidate(cands[i], sig[cands[i].id]!, cands[j], sig[cands[j].id]!) {
                uf.union(i, j)
            }
        }
        var groups: [Int: [AssetInfo]] = [:]
        for i in cands.indices { groups[uf.find(i), default: []].append(cands[i]) }
        for members in groups.values.filter({ $0.count > 1 }).sorted(by: { $0[0].id < $1[0].id }) {
            let keeper = members.min(by: dupKeeperOrder)!
            let gid = UUID()
            consumed.insert(keeper.id)
            for m in members where m.id != keeper.id {
                consumed.insert(m.id)
                guard !m.isFavorite else { continue }
                let verified = framesMatch(sig[m.id]!, sig[keeper.id]!)
                emit(m, keeper: keeper, group: gid,
                     reason: verified ? "Exact duplicate of a video you're keeping"
                                      : "Looks like an exact duplicate (not checked inside)",
                     ticked: verified, kind: .exactDuplicate)
            }
        }

        // 2. Accidental, 3. Screen recording.
        for v in videos where !consumed.contains(v.id) && !v.isFavorite {
            if let s = sig[v.id], s.duration <= T.accidentalMaxDuration, s.sampled,
               s.badFrameRatio >= T.accidentalBadFrameRatio, !s.anyFaces {
                consumed.insert(v.id)
                emit(v, keeper: nil, group: UUID(), reason: "Looks like an accidental recording", ticked: true,
                     kind: .accidental)
            } else if v.isScreenRecording {
                consumed.insert(v.id)
                emit(v, keeper: nil, group: UUID(), reason: "Screen recording", ticked: false, kind: .screenRecording)
            }
        }

        // 4. Takes.
        let takeCands = videos.filter { !consumed.contains($0.id) && $0.creationDate != nil && sig[$0.id]?.sampled == true }
        var tuf = UnionFind(count: takeCands.count)
        for i in takeCands.indices {
            for j in takeCands.indices where j > i {
                guard let di = takeCands[i].creationDate, let dj = takeCands[j].creationDate,
                      abs(di.timeIntervalSince(dj)) <= T.takesWindow,
                      let d = sig[takeCands[i].id]!.sequenceDistance(to: sig[takeCands[j].id]!),
                      d <= T.takeMatchDistance else { continue }
                tuf.union(i, j)
            }
        }
        var tgroups: [Int: [AssetInfo]] = [:]
        for i in takeCands.indices { tgroups[tuf.find(i), default: []].append(takeCands[i]) }
        for members in tgroups.values.filter({ $0.count > 1 }).sorted(by: { $0[0].id < $1[0].id }) {
            let keeper = members.min { takeKeeperOrder($0, $1, sig) }!
            let gid = UUID()
            for m in members {
                consumed.insert(m.id)
                guard m.id != keeper.id, !m.isFavorite else { continue }
                emit(m, keeper: keeper, group: gid, reason: "Another take of a video you're keeping", ticked: false,
                     kind: .take)
            }
        }

        // 5. Long and boring.
        for v in videos where !consumed.contains(v.id) && !v.isFavorite {
            if let s = sig[v.id], s.duration >= T.longMinDuration, s.sampled,
               s.change < T.boringChange || s.badFrameRatio >= T.boringBadFrameRatio {
                consumed.insert(v.id)
                emit(v, keeper: nil, group: UUID(), reason: "Long clip with little happening", ticked: false,
                     kind: .longBoring)
            }
        }

        // 6. Likely takes: unsampled videos close in time whose posters look alike (Maybe only).
        let likelyCands = videos.filter {
            !consumed.contains($0.id) && $0.creationDate != nil && sig[$0.id].map { !$0.sampled } == true
        }
        var luf = UnionFind(count: likelyCands.count)
        for i in likelyCands.indices {
            for j in likelyCands.indices where j > i {
                guard let di = likelyCands[i].creationDate, let dj = likelyCands[j].creationDate,
                      abs(di.timeIntervalSince(dj)) <= T.takesWindow,
                      sig[likelyCands[i].id]!.posterPrint.distance(to: sig[likelyCands[j].id]!.posterPrint)
                        <= T.likelyTakePosterDistance else { continue }
                luf.union(i, j)
            }
        }
        var lgroups: [Int: [AssetInfo]] = [:]
        for i in likelyCands.indices { lgroups[luf.find(i), default: []].append(likelyCands[i]) }
        for members in lgroups.values.filter({ $0.count > 1 }).sorted(by: { $0[0].id < $1[0].id }) {
            let keeper = members.min { takeKeeperOrder($0, $1, sig) }!
            let gid = UUID()
            for m in members {
                consumed.insert(m.id)
                guard m.id != keeper.id, !m.isFavorite else { continue }
                emit(m, keeper: keeper, group: gid, reason: "Looks like another take of a video you're keeping",
                     ticked: false, kind: .likelyTake)
            }
        }

        // 7. Very short, 8. Poor poster (no sampling needed; Maybe only).
        for v in videos where !consumed.contains(v.id) && !v.isFavorite {
            guard let s = sig[v.id] else { continue }
            if s.duration <= T.accidentalMaxDuration {
                emit(v, keeper: nil, group: UUID(), reason: "Very short clip", ticked: false, kind: .veryShort)
            } else if let q = s.posterQuality {
                if QualityThresholds.isDark(q) {
                    emit(v, keeper: nil, group: UUID(), reason: "Looks dark", ticked: false, kind: .poorPoster)
                } else if q.sharpness < QualityThresholds.veryBlurrySharpness {
                    emit(v, keeper: nil, group: UUID(), reason: "Looks blurry", ticked: false, kind: .poorPoster)
                }
            }
        }
        return (out, keepers)
    }

    // MARK: - Helpers

    private static func isExactCandidate(_ a: AssetInfo, _ sa: VideoSignals, _ b: AssetInfo, _ sb: VideoSignals) -> Bool {
        guard let za = a.fileSize, let zb = b.fileSize, za == zb,
              abs(sa.duration - sb.duration) <= T.duplicateDurationTolerance,
              a.pixelWidth == b.pixelWidth, a.pixelHeight == b.pixelHeight,
              let da = a.creationDate, let db = b.creationDate,
              abs(da.timeIntervalSince(db)) <= T.duplicateDateTolerance,
              AnalysisKit.PerceptualHash.hamming(sa.posterDHash, sb.posterDHash) == 0,
              sa.posterPrint.distance(to: sb.posterPrint) <= T.duplicatePrintDistance else { return false }
        // Both sampled and the inside differs: not a duplicate (e.g. same black first frame).
        if sa.sampled, sb.sampled, !framesMatch(sa, sb) { return false }
        return true
    }

    /// Both sampled, same frame count, and every frame pair within the duplicate print distance.
    private static func framesMatch(_ a: VideoSignals, _ b: VideoSignals) -> Bool {
        guard a.sampled, b.sampled, a.frames.count == b.frames.count else { return false }
        return zip(a.frames, b.frames).allSatisfy { $0.print.distance(to: $1.print) <= T.duplicatePrintDistance }
    }

    /// favourite -> in album -> earliest creation -> id
    private static func dupKeeperOrder(_ a: AssetInfo, _ b: AssetInfo) -> Bool {
        if a.isFavorite != b.isFavorite { return a.isFavorite }
        if a.isInUserAlbum != b.isInUserAlbum { return a.isInUserAlbum }
        let da = a.creationDate ?? .distantFuture, db = b.creationDate ?? .distantFuture
        if da != db { return da < db }
        return a.id < b.id
    }

    /// (unsampled videos use their poster's sharpness)
    /// favourite -> more good-face frames -> higher median sharpness -> fewer bad frames -> longer -> earlier -> id
    private static func takeKeeperOrder(_ a: AssetInfo, _ b: AssetInfo, _ sig: [String: VideoSignals]) -> Bool {
        if a.isFavorite != b.isFavorite { return a.isFavorite }
        let sa = sig[a.id]!, sb = sig[b.id]!
        if sa.goodFaceFrames != sb.goodFaceFrames { return sa.goodFaceFrames > sb.goodFaceFrames }
        if sa.keeperSharpness != sb.keeperSharpness { return sa.keeperSharpness > sb.keeperSharpness }
        let ba = sa.frames.filter(\.isBad).count, bb = sb.frames.filter(\.isBad).count
        if ba != bb { return ba < bb }
        if sa.duration != sb.duration { return sa.duration > sb.duration }
        let da = a.creationDate ?? .distantFuture, db = b.creationDate ?? .distantFuture
        if da != db { return da < db }
        return a.id < b.id
    }
}
