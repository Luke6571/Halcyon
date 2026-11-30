import XCTest
import Foundation
import LibraryKit
import AnalysisKit
@testable import Recommender

final class KeeperQualityTests: XCTestCase {
    private func asset(_ id: String, w: Int = 100, h: Int = 100, size: Int64? = 1000,
                       fav: Bool = false, album: Bool = false) -> AssetInfo {
        AssetInfo(id: id, creationDate: Date(timeIntervalSince1970: 1000), modificationDate: nil, mediaType: .image,
                  pixelWidth: w, pixelHeight: h, fileSize: size,
                  isFavorite: fav, isScreenshot: false, isInUserAlbum: album, hasAdjustments: false)
    }
    private func sig(sharp: Double = 0.01, dark: Double = 0, bright: Double = 0, eyes: Int = 0,
                     face: Double? = 0.5, aes: Double? = nil) -> QualitySignals {
        QualitySignals(sharpness: sharp, meanLuma: 0.5, darkFraction: dark, brightFraction: bright,
                       aesthetics: aes, faceCount: 1, faceQuality: face, eyesClosedCount: eyes)
    }
    private func sim(_ d: Float) -> (String, String) -> NearSimilarity? { { _, _ in NearSimilarity(distance: d, hamming: 2) } }

    func test_eyesOpenBeatsHigherResolution_whenNotDownscale() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 200, h: 200), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(eyes: 1), "b": sig()]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.3))
        XCTAssertEqual(s.map(\.id), ["a"])
        XCTAssertEqual(s[0].keeperID, "b")
    }

    func test_downscaledCopy_resolutionWins() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 200, h: 100), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(eyes: 1), "b": sig()]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.05))
        XCTAssertEqual(s.map(\.id), ["b"])
        XCTAssertEqual(s[0].keeperID, "a")
    }

    func test_smallSharpnessDifference_doesNotFlip() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 100, h: 100), asset("b", w: 110, h: 100)])
        let q: [String: QualitySignals] = ["a": sig(sharp: 0.011), "b": sig(sharp: 0.010)]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.3))
        XCTAssertEqual(s[0].keeperID, "b") // today's rule: larger area
    }

    func test_missingSignals_fallsBackToTodaysRule() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b", w: 110, h: 100)])
        let s = Recommender.suggestions(for: [g], quality: { $0 == "a" ? self.sig() : nil }, similarity: sim(0.3))
        XCTAssertEqual(s[0].keeperID, "b")
        XCTAssertEqual(s[0].reason, "Similar to a photo you're keeping")
    }

    func test_favouriteStillWins_evenWithEyesClosed() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", fav: true), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(eyes: 2), "b": sig()]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1))
        XCTAssertEqual(s.map(\.id), ["b"])
        XCTAssertEqual(s[0].keeperID, "a")
    }

    func test_memberReason_namesEyes() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(eyes: 1), "b": sig()]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1))
        XCTAssertEqual(s[0].reason, "Near-duplicate · eyes closed — the kept shot has eyes open")
        XCTAssertTrue(s[0].startsTicked)
    }

    func test_memberReason_darker() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(dark: 0.5), "b": sig()]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.3))
        XCTAssertEqual(s[0].reason, "Similar shot · darker than the kept shot")
        XCTAssertFalse(s[0].startsTicked)
    }

    func test_memberReason_washedOut() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(bright: 0.5), "b": sig()]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1))
        XCTAssertEqual(s[0].reason, "Near-duplicate · more washed out than the kept shot")
    }

    func test_exactGroup_reasonUnchanged() {
        let g = DuplicateGroup(kind: .exact, members: [asset("a"), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(eyes: 1), "b": sig()]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1))
        XCTAssertEqual(s[0].reason, "Exact duplicate of a photo you're keeping")
    }

    /// Keeper is "b" (listed second, larger area loses nothing: equal area, so only the quality step decides).
    private func reason(_ a: QualitySignals, _ b: QualitySignals) -> (keeper: String?, reason: String?) {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        let q: [String: QualitySignals] = ["a": a, "b": b]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1))
        return (s.first?.keeperID, s.first?.reason)
    }

    func test_faces_decideAndReason() {
        let r = reason(sig(face: 0.3), sig(face: 0.5))
        XCTAssertEqual(r.keeper, "b")
        XCTAssertEqual(r.reason, "Near-duplicate · faces look better in the kept shot")
        // within margin: today's rule (equal everything -> lowest id "a" keeps)
        XCTAssertEqual(reason(sig(face: 0.45), sig(face: 0.5)).keeper, "a")
    }

    func test_sharpness_decideAndReason() {
        let r = reason(sig(sharp: 0.005), sig(sharp: 0.01))
        XCTAssertEqual(r.keeper, "b")
        XCTAssertEqual(r.reason, "Near-duplicate · blurrier than the kept shot")
    }

    func test_exposure_marginApplies() {
        XCTAssertEqual(reason(sig(dark: 0.1), sig()).keeper, "a")
        XCTAssertEqual(reason(sig(dark: 0.2), sig()).keeper, "b")
    }

    func test_aesthetics_decideAndReason_notSameShot() {
        // distance 0.3 > autoTickDistance: not the same shot, so aesthetics still decides.
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        func run(_ a: Double, _ b: Double) -> [Suggestion] {
            let q: [String: QualitySignals] = ["a": sig(aes: a), "b": sig(aes: b)]
            return Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.3))
        }
        let s = run(-0.2, 0.2)
        XCTAssertEqual(s[0].keeperID, "b")
        XCTAssertEqual(s[0].reason, "Similar shot · lower quality than the kept shot")
        XCTAssertEqual(run(0.1, 0.2)[0].keeperID, "a")
    }

    func test_aesthetics_ignoredForSameShot_largerFileStaysKeeper() {
        // a: smaller file, aesthetics 0.7 (re-encode); b: larger file, aesthetics -0.2 (original).
        let g = DuplicateGroup(kind: .near, members: [asset("a", size: 500), asset("b", size: 2000)])
        let q: [String: QualitySignals] = ["a": sig(aes: 0.7), "b": sig(aes: -0.2)]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1))
        XCTAssertEqual(s.map(\.id), ["a"])
        XCTAssertEqual(s[0].keeperID, "b")
        XCTAssertFalse(s[0].reason.contains("lower quality"))
        // exact groups are same-shot too
        let e = DuplicateGroup(kind: .exact, members: [asset("a", size: 500), asset("b", size: 2000)])
        let se = Recommender.suggestions(for: [e], quality: { q[$0] }, similarity: sim(0.1))
        XCTAssertEqual(se[0].keeperID, "b")
    }

    func test_anyMemberMissingSignals_usesTodaysRuleForWholeGroup() {
        // a: eyes closed (largest), b: no signals, c: eyes open. Today's rule keeps a.
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 120, h: 100), asset("b"), asset("c")])
        let q: [String: QualitySignals] = ["a": sig(eyes: 1), "c": sig()]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1))
        XCTAssertEqual(Set(s.map(\.id)), ["b", "c"])
        XCTAssertTrue(s.allSatisfy { $0.keeperID == "a" })
        XCTAssertFalse(s.contains { $0.reason.contains("eyes") })
    }
}
