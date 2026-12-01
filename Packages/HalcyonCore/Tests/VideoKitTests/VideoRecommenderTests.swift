import AnalysisKit
import Foundation
import LibraryKit
import Recommender
import XCTest
@testable import VideoKit

final class VideoRecommenderTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func asset(_ id: String, at offset: TimeInterval = 0, size: Int64? = 1000, fav: Bool = false,
                       album: Bool = false, screenRec: Bool = false, duration: TimeInterval = 10) -> AssetInfo {
        AssetInfo(id: id, creationDate: t0.addingTimeInterval(offset), modificationDate: nil, mediaType: .video,
                  pixelWidth: 1920, pixelHeight: 1080, fileSize: size, isFavorite: fav, isScreenshot: false,
                  isInUserAlbum: album, hasAdjustments: false, duration: duration, isScreenRecording: screenRec)
    }

    private func fp(_ v: [Float]) -> FeaturePrint {
        FeaturePrint(data: v.withUnsafeBufferPointer { Data(buffer: $0) }, elementCount: v.count)
    }

    private func frame(_ v: [Float], sharp: Double = 0.01, luma: Double = 0.5, dark: Double = 0,
                       faces: Int = 0, closed: Int = 0) -> VideoFrameSignals {
        VideoFrameSignals(quality: QualitySignals(sharpness: sharp, meanLuma: luma, darkFraction: dark,
                                                  brightFraction: 0, faceCount: faces, eyesClosedCount: closed),
                          print: fp(v), blackProbability: nil, plainProbability: nil)
    }

    private func sig(duration: TimeInterval = 10, hash: UInt64 = 1, poster: [Float] = [0, 0],
                     frames: [VideoFrameSignals] = [], pq: QualitySignals? = nil) -> VideoSignals {
        VideoSignals(duration: duration, posterDHash: hash, posterPrint: fp(poster), frames: frames, posterQuality: pq)
    }

    private func pquality(sharp: Double = 0.01, luma: Double = 0.5, dark: Double = 0) -> QualitySignals {
        QualitySignals(sharpness: sharp, meanLuma: luma, darkFraction: dark, brightFraction: 0, faceCount: 0,
                       eyesClosedCount: 0)
    }

    private func moving(_ base: Float = 0) -> [VideoFrameSignals] {
        (0..<4).map { frame([base + Float($0), 0]) }
    }

    private func run(_ videos: [AssetInfo], _ s: [String: VideoSignals]) -> (suggestions: [Suggestion], keepers: [String: AssetInfo]) {
        VideoRecommender.suggestions(for: videos, signals: { s[$0] })
    }

    func test_exactDuplicate_tickedOnlyWhenFramesMatch() {
        let a = asset("a"), b = asset("b", at: 0.5)
        let f = moving()
        let r = run([a, b], ["a": sig(frames: f), "b": sig(frames: f)])
        XCTAssertEqual(r.suggestions.count, 1)
        let s = r.suggestions[0]
        XCTAssertEqual(s.id, "b"); XCTAssertEqual(s.keeperID, "a")
        XCTAssertTrue(s.startsTicked)
        XCTAssertEqual(s.reason, "Exact duplicate of a video you're keeping")
        XCTAssertEqual(s.kind, .video(.exactDuplicate))
        XCTAssertEqual(r.keepers["a"]?.id, "a")
    }

    func test_exactDuplicate_unsampled_isMaybe() {
        let r = run([asset("a"), asset("b", at: 0.5)], ["a": sig(), "b": sig()])
        XCTAssertEqual(r.suggestions.count, 1)
        XCTAssertFalse(r.suggestions[0].startsTicked)
        XCTAssertEqual(r.suggestions[0].reason, "Looks like an exact duplicate (not checked inside)")
    }

    func test_sameBlackPoster_differentFrames_notDuplicate() {
        let black = frame([0, 0], sharp: 0.01, luma: 0.5)
        let r = run([asset("a"), asset("b", at: 0.5)],
                    ["a": sig(frames: [black, frame([0, 0]), frame([0, 0]), frame([0, 0])]),
                     "b": sig(frames: [black, frame([5, 5]), frame([9, 1]), frame([2, 8])])])
        XCTAssertFalse(r.suggestions.contains { $0.kind == .video(.exactDuplicate) })
        XCTAssertTrue(r.suggestions.allSatisfy { !$0.startsTicked })
    }

    func test_accidental_ticked_notWithFaces_notAlbum() {
        let dark = (0..<4).map { _ in frame([0, 0], luma: 0.01, dark: 1) }
        let darkFace = (0..<4).map { _ in frame([0, 0], luma: 0.01, dark: 1, faces: 1) }
        let v = [asset("a", duration: 2), asset("b", at: 5000, duration: 2), asset("c", at: 9000, album: true, duration: 2)]
        let r = run(v, ["a": sig(duration: 2, hash: 1, poster: [1, 1], frames: dark),
                        "b": sig(duration: 2, hash: 2, poster: [2, 2], frames: darkFace),
                        "c": sig(duration: 2, hash: 3, poster: [3, 3], frames: dark)])
        let byID = Dictionary(uniqueKeysWithValues: r.suggestions.map { ($0.id, $0) })
        XCTAssertEqual(byID["b"]?.kind, .video(.veryShort))  // faces: not accidental, still a very short Maybe
        XCTAssertEqual(byID["b"]?.startsTicked, false)
        XCTAssertEqual(byID["a"]?.startsTicked, true)
        XCTAssertEqual(byID["a"]?.reason, "Looks like an accidental recording")
        XCTAssertEqual(byID["c"]?.startsTicked, false)
        XCTAssertEqual(byID["c"]?.reason, "Looks like an accidental recording · in an album")
    }

    func test_screenRecording_maybe() {
        let r = run([asset("a", screenRec: true)], ["a": sig()])
        XCTAssertEqual(r.suggestions.count, 1)
        XCTAssertEqual(r.suggestions[0].kind, .video(.screenRecording))
        XCTAssertFalse(r.suggestions[0].startsTicked)
        XCTAssertEqual(r.suggestions[0].reason, "Screen recording")
    }

    private func takeSignals(_ sharp: Double = 0.01, faces: Int = 0, closed: Int = 0, dur: TimeInterval = 10,
                             hash: UInt64) -> VideoSignals {
        sig(duration: dur, hash: hash, poster: [Float(hash), 9],
            frames: (0..<4).map { frame([Float($0) * 0.01, 0], sharp: sharp, faces: faces, closed: closed) })
    }

    func test_takes_groupAndKeeperOrder() {
        // faces-no-closed beats sharpness; sharpness beats duration; far-away video not grouped.
        let v = [asset("a"), asset("b", at: 60), asset("c", at: 120), asset("far", at: 5000)]
        let r = run(v, ["a": takeSignals(0.9, hash: 10), "b": takeSignals(0.1, faces: 1, hash: 11),
                        "c": takeSignals(0.5, faces: 1, closed: 1, hash: 12),
                        "far": takeSignals(0.5, hash: 13)])
        XCTAssertEqual(Set(r.suggestions.map(\.id)), ["a", "c"])
        XCTAssertTrue(r.suggestions.allSatisfy { $0.keeperID == "b" && !$0.startsTicked
            && $0.reason == "Another take of a video you're keeping" && $0.kind == .video(.take) })
        XCTAssertEqual(r.keepers["b"]?.id, "b")
    }

    func test_takes_sharpnessThenEarlier() {
        let v = [asset("a", at: 100), asset("b", at: 0)]
        let r = run(v, ["a": takeSignals(0.5, hash: 10), "b": takeSignals(0.5, hash: 11)])
        XCTAssertEqual(r.suggestions.map(\.id), ["a"])
        XCTAssertEqual(r.suggestions[0].keeperID, "b")
    }

    func test_takes_favouriteAlwaysKeeper() {
        let v = [asset("a"), asset("fav", at: 60, fav: true)]
        let r = run(v, ["a": takeSignals(0.9, faces: 1, hash: 10), "fav": takeSignals(0.0001, hash: 11)])
        XCTAssertEqual(r.suggestions.map(\.id), ["a"])
        XCTAssertEqual(r.suggestions[0].keeperID, "fav")
        XCTAssertFalse(r.suggestions.contains { $0.id == "fav" })
    }

    func test_longBoring_lowChangeOrDark() {
        let still = (0..<4).map { _ in frame([0, 0]) }
        let darkF = (0..<4).map { frame([Float($0) * 5, 0], luma: 0.01, dark: 1) }
        let lively = (0..<4).map { frame([Float($0) * 5, 0]) }
        let v = [asset("still", duration: 90), asset("dark", at: 5000, duration: 90),
                 asset("lively", at: 9000, duration: 90), asset("unsampled", at: 20000, duration: 90)]
        let r = run(v, ["still": sig(duration: 90, hash: 1, poster: [1, 1], frames: still),
                        "dark": sig(duration: 90, hash: 2, poster: [2, 2], frames: darkF),
                        "lively": sig(duration: 90, hash: 3, poster: [3, 3], frames: lively),
                        "unsampled": sig(duration: 90, hash: 4, poster: [4, 4])])
        XCTAssertEqual(Set(r.suggestions.map(\.id)), ["still", "dark"])
        XCTAssertTrue(r.suggestions.allSatisfy { !$0.startsTicked && $0.kind == .video(.longBoring)
            && $0.reason == "Long clip with little happening" })
    }

    func test_favourite_neverSuggested() {
        let dark = (0..<4).map { _ in frame([0, 0], luma: 0.01, dark: 1) }
        let r = run([asset("a", fav: true, screenRec: true, duration: 2), asset("b", at: 50, fav: true, duration: 2)],
                    ["a": sig(duration: 2, frames: dark), "b": sig(duration: 2, hash: 7, poster: [7, 7], frames: dark)])
        XCTAssertTrue(r.suggestions.isEmpty)
    }

    func test_order_firstMatchWins() {
        // Screen recording that is also accidental-looking: accidental (rule 2) wins over screen recording (3).
        let dark = (0..<4).map { _ in frame([0, 0], luma: 0.01, dark: 1) }
        let r = run([asset("a", screenRec: true, duration: 2)], ["a": sig(duration: 2, frames: dark)])
        XCTAssertEqual(r.suggestions.map(\.kind), [.video(.accidental)])
        // Duplicate that is also a screen recording: duplicate wins.
        let d = run([asset("x", screenRec: true), asset("y", at: 0.2, screenRec: true)], ["x": sig(), "y": sig()])
        XCTAssertEqual(d.suggestions.map(\.kind), [.video(.exactDuplicate)])
    }

    func test_unknownSize_neverDuplicate() {
        let far = sig(hash: 99, poster: [50, 50])
        let r = run([asset("a", size: nil), asset("b", at: 0.5, size: nil)], ["a": sig(), "b": far])
        XCTAssertTrue(r.suggestions.isEmpty)
        let r2 = run([asset("a", size: 5), asset("b", at: 0.5, size: nil)], ["a": sig(), "b": far])
        XCTAssertTrue(r2.suggestions.isEmpty)
    }

    func test_exactDuplicate_keeperOrder_andAlbum() {
        let r = run([asset("a", at: 0), asset("b", at: 0.4, album: true), asset("c", at: 0.8)],
                    ["a": sig(), "b": sig(), "c": sig()])
        // album beats earliest: b is the keeper.
        XCTAssertEqual(Set(r.suggestions.map(\.id)), ["a", "c"])
        XCTAssertTrue(r.suggestions.allSatisfy { $0.keeperID == "b" })
        let r2 = run([asset("a", fav: true), asset("b", at: 0.4, album: true)], ["a": sig(), "b": sig()])
        XCTAssertEqual(r2.suggestions.first?.keeperID, "a")
        XCTAssertEqual(r2.suggestions.first?.reason, "Looks like an exact duplicate (not checked inside) · in an album")
        XCTAssertEqual(r2.suggestions.first?.startsTicked, false)
    }

    // MARK: - Tuning (2026-12-01)

    func test_thresholds_tuned() {
        XCTAssertEqual(VideoThresholds.accidentalMaxDuration, 5)
        XCTAssertEqual(VideoThresholds.longMinDuration, 30)
        XCTAssertEqual(VideoThresholds.boringChange, 0.22)
        XCTAssertEqual(VideoThresholds.boringBadFrameRatio, 0.6)
        XCTAssertEqual(VideoThresholds.takesWindow, 900)
        XCTAssertEqual(VideoThresholds.takeMatchDistance, 0.42)
        XCTAssertEqual(VideoThresholds.framesLong, 4)
        XCTAssertEqual(VideoThresholds.framesShort, 4)
        XCTAssertEqual(VideoThresholds.timeout, 15)
        XCTAssertEqual(VideoThresholds.maxConcurrentSampling, 3)
        XCTAssertEqual(VideoThresholds.takePosterGate, 0.5)
    }

    func test_takesWindow_900() {
        let v = [asset("a"), asset("b", at: 899)]
        let r = run(v, ["a": takeSignals(0.9, hash: 10), "b": takeSignals(0.1, hash: 11)])
        XCTAssertEqual(r.suggestions.count, 1)
        let r2 = run([asset("a"), asset("b", at: 901)], ["a": takeSignals(0.9, hash: 10), "b": takeSignals(0.1, hash: 11)])
        XCTAssertTrue(r2.suggestions.isEmpty)
    }

    func test_veryShort_maybe_upTo5s_notWhenAccidental() {
        let r = run([asset("a", duration: 5), asset("b", at: 5000, duration: 6)],
                    ["a": sig(duration: 5, hash: 1, poster: [1, 1]), "b": sig(duration: 6, hash: 2, poster: [2, 2])])
        XCTAssertEqual(r.suggestions.map(\.id), ["a"])
        XCTAssertEqual(r.suggestions[0].kind, .video(.veryShort))
        XCTAssertEqual(r.suggestions[0].reason, "Very short clip")
        XCTAssertFalse(r.suggestions[0].startsTicked)
        // Accidental (sampled, dark) wins and stays ticked.
        let dark = (0..<4).map { _ in frame([0, 0], luma: 0.01, dark: 1) }
        let r2 = run([asset("c", duration: 4)], ["c": sig(duration: 4, frames: dark)])
        XCTAssertEqual(r2.suggestions.map(\.kind), [.video(.accidental)])
    }

    func test_poorPoster_darkOrBlurry_unsampledOrSampledUnmatched() {
        let v = [asset("dark"), asset("blur", at: 5000), asset("ok", at: 10000), asset("sampled", at: 15000)]
        let r = run(v, ["dark": sig(hash: 1, poster: [1, 1], pq: pquality(luma: 0.01, dark: 1)),
                        "blur": sig(hash: 2, poster: [2, 2], pq: pquality(sharp: 0.00001)),
                        "ok": sig(hash: 3, poster: [3, 3], pq: pquality()),
                        "sampled": sig(hash: 4, poster: [4, 4], frames: moving(), pq: pquality(sharp: 0.00001))])
        let byID = Dictionary(uniqueKeysWithValues: r.suggestions.map { ($0.id, $0) })
        XCTAssertEqual(byID["dark"]?.reason, "Looks dark")
        XCTAssertEqual(byID["blur"]?.reason, "Looks blurry")
        XCTAssertNil(byID["ok"])
        XCTAssertEqual(byID["sampled"]?.kind, .video(.poorPoster))
        XCTAssertTrue(r.suggestions.allSatisfy { !$0.startsTicked && $0.kind == .video(.poorPoster) })
    }

    func test_likelyTake_groupKeepsBestByPosterSharpness() {
        let v = [asset("a"), asset("b", at: 100), asset("c", at: 200), asset("far", at: 5000)]
        let r = run(v, ["a": sig(hash: 1, poster: [0, 0], pq: pquality(sharp: 0.1)),
                        "b": sig(hash: 2, poster: [0.1, 0], pq: pquality(sharp: 0.9)),
                        "c": sig(hash: 3, poster: [0.2, 0], pq: pquality(sharp: 0.5)),
                        "far": sig(hash: 4, poster: [0, 0], pq: pquality())])
        XCTAssertEqual(Set(r.suggestions.map(\.id)), ["a", "c"])
        XCTAssertTrue(r.suggestions.allSatisfy { $0.keeperID == "b" && !$0.startsTicked && $0.kind == .video(.likelyTake)
            && $0.reason == "Looks like another take of a video you're keeping" })
        XCTAssertEqual(r.keepers["b"]?.id, "b")
    }

    func test_likelyTake_favouriteKeeper_neverSuggested_albumNeverTicked() {
        let v = [asset("a", fav: true), asset("b", at: 10), asset("c", at: 20, album: true)]
        let r = run(v, ["a": sig(hash: 1, poster: [0, 0], pq: pquality(sharp: 0.0001)),
                        "b": sig(hash: 2, poster: [0, 0], pq: pquality(sharp: 0.9)),
                        "c": sig(hash: 3, poster: [0, 0], pq: pquality(sharp: 0.9))])
        XCTAssertFalse(r.suggestions.contains { $0.id == "a" })
        XCTAssertTrue(r.suggestions.allSatisfy { $0.keeperID == "a" && !$0.startsTicked })
        XCTAssertEqual(r.suggestions.first { $0.id == "c" }?.reason,
                       "Looks like another take of a video you're keeping · in an album")
    }

    func test_likelyTake_posterDistanceAbove03_notGrouped() {
        let r = run([asset("a"), asset("b", at: 10)],
                    ["a": sig(hash: 1, poster: [0, 0], pq: pquality()), "b": sig(hash: 2, poster: [0.31, 0], pq: pquality())])
        XCTAssertTrue(r.suggestions.isEmpty)
    }

    func test_newKinds_favouritesNeverSuggested_neverTicked() {
        let dark = pquality(luma: 0.01, dark: 1)
        let r = run([asset("f1", fav: true, duration: 3), asset("f2", at: 5000, fav: true), asset("n", at: 9000, duration: 2)],
                    ["f1": sig(duration: 3, hash: 1, poster: [1, 1], pq: dark), "f2": sig(hash: 2, poster: [2, 2], pq: dark),
                     "n": sig(duration: 2, hash: 3, poster: [3, 3], pq: dark)])
        XCTAssertEqual(r.suggestions.map(\.id), ["n"])
        XCTAssertEqual(r.suggestions[0].kind, .video(.veryShort))
        XCTAssertFalse(r.suggestions[0].startsTicked)
        let all = run([asset("a", album: true, duration: 2), asset("b", at: 3000, album: true)],
                      ["a": sig(duration: 2, hash: 1, poster: [1, 1]), "b": sig(hash: 2, poster: [2, 2], pq: dark)])
        XCTAssertFalse(all.suggestions.isEmpty)
        XCTAssertTrue(all.suggestions.allSatisfy { !$0.startsTicked })
    }

    func test_ruleOrder_longBoringBeforeLikelyTake() {
        let still = (0..<4).map { _ in frame([0, 0]) }
        let r = run([asset("a", duration: 90), asset("b", at: 10, duration: 90)],
                    ["a": sig(duration: 90, hash: 1, poster: [0, 0], frames: still, pq: pquality()),
                     "b": sig(duration: 90, hash: 2, poster: [0, 0], pq: pquality())])
        // a is sampled+boring; a and b are grouped as takes? b unsampled so no take; a longBoring.
        XCTAssertEqual(r.suggestions.first { $0.id == "a" }?.kind, .video(.longBoring))
    }

    func test_ruleOrder_takeBeatsLikelyTake() {
        // Same posters (likely-take distance 0) but both sampled and matching: the take rule claims them.
        let r = run([asset("a"), asset("b", at: 60)],
                    ["a": sig(hash: 1, poster: [0, 0], frames: moving(), pq: pquality(sharp: 0.9)),
                     "b": sig(hash: 2, poster: [0, 0], frames: moving(), pq: pquality(sharp: 0.1))])
        XCTAssertEqual(r.suggestions.map(\.kind), [.video(.take)])
    }
}
