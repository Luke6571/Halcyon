import XCTest
import Foundation
import LibraryKit
import AnalysisKit
@testable import Recommender

final class RecommenderTests: XCTestCase {
    private func asset(
        _ id: String, w: Int = 100, h: Int = 100, size: Int64? = 1000,
        date: Date? = Date(timeIntervalSince1970: 1000),
        fav: Bool = false, album: Bool = false
    ) -> AssetInfo {
        AssetInfo(id: id, creationDate: date, modificationDate: nil, mediaType: .image,
                  pixelWidth: w, pixelHeight: h, fileSize: size,
                  isFavorite: fav, isScreenshot: false, isInUserAlbum: album, hasAdjustments: false)
    }

    /// Every member is directly within the auto-tick bound of the keeper.
    private let close: (String, String) -> NearSimilarity? = { _, _ in NearSimilarity(distance: 0.1, hamming: 2) }

    private func suggest(_ groups: [DuplicateGroup]) -> [Suggestion] {
        Recommender.suggestions(for: groups, similarity: close)
    }

    func test_keeperIsFavorite_evenIfLowerResolution() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 400, h: 400), asset("b", w: 100, h: 100, fav: true)])
        let s = suggest([g])
        XCTAssertEqual(s.map(\.id), ["a"])
        XCTAssertEqual(s[0].keeperID, "b")
    }

    func test_favoritesNeverSuggested_allFavoriteGroupYieldsNone() {
        let g = DuplicateGroup(kind: .exact, members: [asset("a", fav: true), asset("b", fav: true)])
        XCTAssertTrue(suggest([g]).isEmpty)
    }

    func test_multipleFavorites_noneSuggested_nonFavoriteIs() {
        let g = DuplicateGroup(kind: .exact, members: [asset("a", fav: true), asset("b", fav: true), asset("c")])
        XCTAssertEqual(suggest([g]).map(\.id), ["c"])
    }

    func test_neverSuggestsEveryMember() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b"), asset("c")])
        let s = suggest([g])
        XCTAssertEqual(s.count, 2)
        XCTAssertFalse(s.map(\.id).contains(s[0].keeperID))
    }

    func test_albumMember_startsUnticked_withSuffix() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b", album: true)])
        let s = suggest([g])
        XCTAssertEqual(s.count, 1)
        XCTAssertFalse(s[0].startsTicked)
        XCTAssertEqual(s[0].reason, "Near-duplicate of a photo you're keeping · in an album")
    }

    func test_reasonCopy_exactAndNear() {
        let exact = DuplicateGroup(kind: .exact, members: [asset("a"), asset("b")])
        XCTAssertEqual(suggest([exact])[0].reason, "Exact duplicate of a photo you're keeping")
        XCTAssertTrue(suggest([exact])[0].startsTicked)
        let low = DuplicateGroup(kind: .near, members: [asset("a", w: 200, h: 200), asset("b")])
        XCTAssertEqual(suggest([low])[0].reason, "Near-duplicate · lower resolution than the kept copy")
        let same = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        XCTAssertEqual(suggest([same])[0].reason, "Near-duplicate of a photo you're keeping")
    }

    func test_tieBreak_isDeterministic() {
        // resolution tie -> larger file wins
        let g1 = DuplicateGroup(kind: .exact, members: [asset("a", size: 10), asset("b", size: 20)])
        XCTAssertEqual(suggest([g1])[0].keeperID, "b")
        // size tie -> earliest date wins; nil date last
        let g2 = DuplicateGroup(kind: .exact, members: [
            asset("a", date: nil), asset("b", date: Date(timeIntervalSince1970: 5)), asset("c", date: Date(timeIntervalSince1970: 1))])
        XCTAssertEqual(suggest([g2])[0].keeperID, "c")
        // full tie -> lowest id, regardless of member order
        let m = [asset("z"), asset("m"), asset("q")]
        XCTAssertEqual(suggest([DuplicateGroup(kind: .exact, members: m)])[0].keeperID, "m")
        XCTAssertEqual(suggest([DuplicateGroup(kind: .exact, members: m.reversed())])[0].keeperID, "m")
        // nil fileSize sorts below non-nil
        let g3 = DuplicateGroup(kind: .exact, members: [asset("a", size: nil), asset("b", size: 1)])
        XCTAssertEqual(suggest([g3])[0].keeperID, "b")
    }

    // MARK: Direct similarity to the keeper (C1)

    func test_chainedMemberFarFromKeeper_notSuggested() {
        // Chain a~b~c~d grouped transitively; only b is directly close to keeper a.
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b"), asset("c"), asset("d")])
        let distances: [String: Float] = ["b": 0.15, "c": 0.5, "d": 0.8]
        let s = Recommender.suggestions(for: [g]) { keeper, member in
            XCTAssertEqual(keeper, "a")
            return distances[member].map { NearSimilarity(distance: $0, hamming: 2) }
        }
        XCTAssertEqual(s.map(\.id), ["b"])
        XCTAssertTrue(s[0].startsTicked)
        // nil similarity (not comparable) is never suggested either.
        XCTAssertTrue(Recommender.suggestions(for: [g]) { _, _ in nil }.isEmpty)
    }

    func test_nearWithinLooseBound_suggestedUnticked_withSimilarReason() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b"), asset("c"), asset("d", album: true)])
        let sims: [String: NearSimilarity] = [
            "b": NearSimilarity(distance: 0.30, hamming: 2),   // distance over the tight bound
            "c": NearSimilarity(distance: 0.10, hamming: 9),   // hamming over the tight bound
            "d": NearSimilarity(distance: 0.35, hamming: 12),  // at the loose bound, in an album
        ]
        let s = Recommender.suggestions(for: [g]) { _, m in sims[m] }
        XCTAssertEqual(s.map(\.id), ["b", "c", "d"])
        XCTAssertTrue(s.allSatisfy { !$0.startsTicked })
        XCTAssertEqual(s[0].reason, "Similar to a photo you're keeping")
        XCTAssertEqual(s[1].reason, "Similar to a photo you're keeping")
        XCTAssertEqual(s[2].reason, "Similar to a photo you're keeping · in an album")
    }

    func test_nearWithinTightBound_autoTicked() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 200, h: 200), asset("b"), asset("c", w: 200, h: 200)])
        let s = Recommender.suggestions(for: [g]) { _, m in
            m == "b" ? NearSimilarity(distance: 0.20, hamming: 6) : NearSimilarity(distance: 0.05, hamming: 0)
        }
        XCTAssertEqual(s.map(\.id), ["b", "c"])
        XCTAssertTrue(s.allSatisfy(\.startsTicked))
        XCTAssertEqual(s[0].reason, "Near-duplicate · lower resolution than the kept copy")
        XCTAssertEqual(s[1].reason, "Near-duplicate of a photo you're keeping")
    }

    func test_nearAutoTickBound_loosened() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b"), asset("c")])
        let sims: [String: NearSimilarity] = [
            "b": NearSimilarity(distance: 0.25, hamming: 8),   // at the tick bound: ticked
            "c": NearSimilarity(distance: 0.26, hamming: 8),   // just past it: Maybe
        ]
        let s = Recommender.suggestions(for: [g]) { _, m in sims[m] }
        XCTAssertEqual(s.first { $0.id == "b" }?.startsTicked, true)
        XCTAssertEqual(s.first { $0.id == "c" }?.startsTicked, false)
    }

    func test_exactGroup_ignoresSimilarity() {
        let g = DuplicateGroup(kind: .exact, members: [asset("a"), asset("b")])
        let s = Recommender.suggestions(for: [g]) { _, _ in nil }
        XCTAssertEqual(s.map(\.id), ["b"])
        XCTAssertTrue(s[0].startsTicked)
    }

    func test_kind_setPerGroupKind() {
        let exact = DuplicateGroup(kind: .exact, members: [asset("a"), asset("b")])
        let near = DuplicateGroup(kind: .near, members: [asset("c"), asset("d")])
        let s = suggest([exact, near])
        XCTAssertEqual(s.first { $0.id == "b" }?.kind, .exactDuplicate)
        XCTAssertEqual(s.first { $0.id == "d" }?.kind, .nearDuplicate)
        XCTAssertEqual(s.first { $0.id == "b" }?.isExactDuplicate, true)
        XCTAssertEqual(s.first { $0.id == "d" }?.isExactDuplicate, false)
    }
}
