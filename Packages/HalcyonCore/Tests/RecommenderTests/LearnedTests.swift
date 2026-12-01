import XCTest
import Foundation
import LibraryKit
import AnalysisKit
@testable import Recommender

final class LearnedTests: XCTestCase {
    private func asset(_ id: String, w: Int = 100, h: Int = 100, size: Int64? = 1000,
                       fav: Bool = false, album: Bool = false) -> AssetInfo {
        AssetInfo(id: id, creationDate: Date(timeIntervalSince1970: 1000), modificationDate: nil, mediaType: .image,
                  pixelWidth: w, pixelHeight: h, fileSize: size,
                  isFavorite: fav, isScreenshot: false, isInUserAlbum: album, hasAdjustments: false)
    }
    private func sig(sharp: Double = 0.01, dark: Double = 0, eyes: Int = 0, face: Double? = 0.5) -> QualitySignals {
        QualitySignals(sharpness: sharp, meanLuma: 0.5, darkFraction: dark, brightFraction: 0,
                       aesthetics: nil, faceCount: 1, faceQuality: face, eyesClosedCount: eyes)
    }
    private func sim(_ d: Float) -> (String, String) -> NearSimilarity? { { _, _ in NearSimilarity(distance: d, hamming: 2) } }
    /// P(a better than b): `winner` beats anyone with probability `p`.
    private func prefers(_ winner: String, _ p: Double) -> (String, String) -> Double? {
        { a, b in a == winner ? p : (b == winner ? 1 - p : 0.5) }
    }

    // MARK: Keeper pair step

    func test_pairStep_overridesSharpness_butNotEyes() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(sharp: 0.02), "b": sig(sharp: 0.01)]
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1),
                                        pairPreference: prefers("b", 0.8))
        XCTAssertEqual(s.map(\.id), ["a"])
        XCTAssertEqual(s[0].keeperID, "b")
        XCTAssertTrue(s[0].reason.contains("you usually prefer shots like the kept one"), s[0].reason)
        XCTAssertEqual(s[0].reason, "Near-duplicate · you usually prefer shots like the kept one")

        let q2: [String: QualitySignals] = ["a": sig(sharp: 0.02), "b": sig(sharp: 0.01, eyes: 1)]
        let s2 = Recommender.suggestions(for: [g], quality: { q2[$0] }, similarity: sim(0.1),
                                         pairPreference: prefers("b", 0.8))
        XCTAssertEqual(s2[0].keeperID, "a")
        XCTAssertEqual(s2[0].reason, "Near-duplicate · eyes closed — the kept shot has eyes open")
    }

    func test_pairStep_appliesWithoutQualitySignals() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 110), asset("b")])
        let s = Recommender.suggestions(for: [g], quality: { _ in nil }, similarity: sim(0.3),
                                        pairPreference: prefers("b", 0.9))
        XCTAssertEqual(s[0].keeperID, "b")
        XCTAssertEqual(s[0].reason, "Similar shot · you usually prefer shots like the kept one")
    }

    func test_pairStep_exactGroupKeepsExactReason() {
        let g = DuplicateGroup(kind: .exact, members: [asset("a", size: 2000), asset("b")])
        let s = Recommender.suggestions(for: [g], quality: { _ in nil }, similarity: sim(0.1),
                                        pairPreference: prefers("b", 0.9))
        XCTAssertEqual(s[0].keeperID, "b")
        XCTAssertEqual(s[0].reason, "Exact duplicate of a photo you're keeping")
    }

    func test_pairStep_ignoredBelowConfidence() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        let q: [String: QualitySignals] = ["a": sig(sharp: 0.02), "b": sig(sharp: 0.01)]
        let m2 = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1))
        let s = Recommender.suggestions(for: [g], quality: { q[$0] }, similarity: sim(0.1),
                                        pairPreference: prefers("b", 0.6))
        XCTAssertEqual(s, m2)
        XCTAssertEqual(s[0].keeperID, "a")
        XCTAssertEqual(s[0].reason, "Near-duplicate · blurrier than the kept shot")
    }

    func test_pairStep_doesNotBeatDownscale() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 200, h: 100), asset("b")])
        let s = Recommender.suggestions(for: [g], quality: { _ in nil }, similarity: sim(0.05),
                                        pairPreference: prefers("b", 0.95))
        XCTAssertEqual(s.map(\.id), ["b"])
        XCTAssertEqual(s[0].keeperID, "a")
    }

    // MARK: Learned suggestions

    private func learned(_ a: AssetInfo, p: Double?, qualified: Bool = true,
                         protected: Set<String> = [], excluding: Set<String> = []) -> [Suggestion] {
        LearnedSuggester.suggestions(for: [a], pRemove: { _ in p }, qualified: qualified,
                                     protected: protected, excluding: excluding)
    }

    func test_learned_tickedOnlyWhenQualified_notAlbum() {
        let s = learned(asset("a"), p: 0.95)
        XCTAssertEqual(s.count, 1)
        XCTAssertTrue(s[0].startsTicked)
        XCTAssertEqual(s[0].reason, "You usually remove photos like this (95%)")
        XCTAssertEqual(s[0].kind, .learned)
        XCTAssertNil(s[0].keeperID)

        let album = learned(asset("a", album: true), p: 0.95)
        XCTAssertFalse(album[0].startsTicked)
        XCTAssertEqual(album[0].reason, "Might be one you'd remove (95%) · in an album")

        let unq = learned(asset("a"), p: 0.95, qualified: false)
        XCTAssertFalse(unq[0].startsTicked)
        XCTAssertEqual(unq[0].reason, "Might be one you'd remove (95%)")

        let maybe = learned(asset("a"), p: 0.80)
        XCTAssertFalse(maybe[0].startsTicked)
        XCTAssertEqual(maybe[0].reason, "Might be one you'd remove (80%)")

        XCTAssertTrue(learned(asset("a"), p: 0.5).isEmpty)
        XCTAssertTrue(learned(asset("a"), p: nil).isEmpty)
    }

    func test_learned_eachSuggestionHasItsOwnGroup() {
        let s = LearnedSuggester.suggestions(for: [asset("a"), asset("b")], pRemove: { _ in 0.8 },
                                             qualified: true, protected: [], excluding: [])
        XCTAssertEqual(s.count, 2)
        XCTAssertNotEqual(s[0].groupID, s[1].groupID)
    }

    func test_learned_skipsFavouritesProtectedExcluded() {
        XCTAssertTrue(learned(asset("a", fav: true), p: 0.99).isEmpty)
        XCTAssertTrue(learned(asset("a"), p: 0.99, protected: ["a"]).isEmpty)
        XCTAssertTrue(learned(asset("a"), p: 0.99, excluding: ["a"]).isEmpty)
    }

    // MARK: Clutter adjustment

    private func clutter(_ id: String, _ kind: ClutterKind, _ reason: String, ticked: Bool,
                         album: Bool = false) -> Suggestion {
        Suggestion(id: id, asset: asset(id, album: album), groupID: UUID(), keeperID: nil, reason: reason,
                   startsTicked: ticked, kind: .clutter(kind))
    }

    func test_adjust_promotesAndDemotes() {
        let blurry = clutter("a", .blurry, "Blurry", ticked: false)
        let dark = clutter("b", .dark, "Almost completely black", ticked: true)
        let p: [String: Double] = ["a": 0.92, "b": 0.1]
        let out = LearnedSuggester.adjust([blurry, dark], pRemove: { p[$0] }, qualified: true, protected: [])
        XCTAssertEqual(out.count, 2)
        XCTAssertTrue(out[0].startsTicked)
        XCTAssertEqual(out[0].reason, "Blurry · you usually remove these")
        XCTAssertEqual(out[0].id, "a")
        XCTAssertEqual(out[0].groupID, blurry.groupID)
        XCTAssertEqual(out[0].kind, .clutter(.blurry))
        XCTAssertFalse(out[1].startsTicked)
        XCTAssertEqual(out[1].reason, "Almost completely black · you often keep photos like this")

        let unq = LearnedSuggester.adjust([blurry, dark], pRemove: { p[$0] }, qualified: false, protected: [])
        XCTAssertEqual(unq, [blurry, dark])
    }

    func test_adjust_demotionDropsHabitSuffix() {
        let ticked = Suggestion(id: "s", asset: asset("s"), groupID: UUID(), keeperID: nil,
                                reason: "Photo of a screen · you usually remove these", startsTicked: true,
                                kind: .clutter(.screen))
        let out = LearnedSuggester.adjust([ticked], pRemove: { _ in 0.01 }, qualified: true, protected: [])
        XCTAssertFalse(out[0].startsTicked)
        XCTAssertEqual(out[0].reason, "Photo of a screen · you often keep photos like this")
    }

    func test_adjust_neverPromotesProtectedOrAlbum_passesNonClutter() {
        let blurry = clutter("a", .blurry, "Blurry", ticked: false)
        let albumBlurry = clutter("c", .blurry, "Blurry · in an album", ticked: false, album: true)
        let dup = Suggestion(id: "d", asset: asset("d"), groupID: UUID(), keeperID: "k",
                             reason: "Near-duplicate of a photo you're keeping", startsTicked: true, kind: .nearDuplicate)
        let out = LearnedSuggester.adjust([blurry, albumBlurry, dup], pRemove: { $0 == "d" ? 0.05 : 0.99 },
                                          qualified: true, protected: ["a"])
        XCTAssertEqual(out, [blurry, albumBlurry, dup])
    }

    // MARK: Nil scores

    func test_nilScores_changeNothing() {
        let groups = [
            DuplicateGroup(kind: .near, members: [asset("a"), asset("b", w: 120), asset("c", fav: false, album: true)]),
            DuplicateGroup(kind: .exact, members: [asset("d", size: 10), asset("e", size: 20)]),
            DuplicateGroup(kind: .near, members: [asset("f", w: 200), asset("g")]),
        ]
        let q: [String: QualitySignals] = ["a": sig(sharp: 0.05), "b": sig(eyes: 1), "c": sig(dark: 0.4),
                                           "f": sig(), "g": sig(face: 0.9)]
        for d in [Float(0.05), 0.1, 0.3] {
            let m2 = Recommender.suggestions(for: groups, quality: { q[$0] }, similarity: sim(d))
            let m3 = Recommender.suggestions(for: groups, quality: { q[$0] }, similarity: sim(d),
                                             pairPreference: { _, _ in nil })
            XCTAssertFalse(m2.isEmpty)
            XCTAssertEqual(m3, m2)
        }
        let clutterIn = [clutter("x", .blurry, "Blurry", ticked: false), clutter("y", .dark, "Dark", ticked: true)]
        XCTAssertEqual(LearnedSuggester.adjust(clutterIn, pRemove: { _ in nil }, qualified: true, protected: []),
                       clutterIn)
        XCTAssertTrue(LearnedSuggester.suggestions(for: groups.flatMap(\.members), pRemove: { _ in nil },
                                                   qualified: true, protected: [], excluding: []).isEmpty)
    }

    func test_thresholds() {
        XCTAssertEqual(LearningThresholds.maybe, 0.65)
        XCTAssertEqual(LearningThresholds.tick, 0.85)
        XCTAssertEqual(LearningThresholds.demote, 0.20)
        XCTAssertEqual(LearningThresholds.pairConfident, 0.75)
    }
}
