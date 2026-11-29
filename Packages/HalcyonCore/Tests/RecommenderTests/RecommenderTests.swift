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
                  isFavorite: fav, isScreenshot: false, isInUserAlbum: album)
    }

    func test_keeperIsFavorite_evenIfLowerResolution() {
        let g = DuplicateGroup(kind: .near, members: [asset("a", w: 400, h: 400), asset("b", w: 100, h: 100, fav: true)])
        let s = Recommender.suggestions(for: [g])
        XCTAssertEqual(s.map(\.id), ["a"])
        XCTAssertEqual(s[0].keeperID, "b")
    }

    func test_favoritesNeverSuggested_allFavoriteGroupYieldsNone() {
        let g = DuplicateGroup(kind: .exact, members: [asset("a", fav: true), asset("b", fav: true)])
        XCTAssertTrue(Recommender.suggestions(for: [g]).isEmpty)
    }

    func test_multipleFavorites_noneSuggested_nonFavoriteIs() {
        let g = DuplicateGroup(kind: .exact, members: [asset("a", fav: true), asset("b", fav: true), asset("c")])
        XCTAssertEqual(Recommender.suggestions(for: [g]).map(\.id), ["c"])
    }

    func test_neverSuggestsEveryMember() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b"), asset("c")])
        let s = Recommender.suggestions(for: [g])
        XCTAssertEqual(s.count, 2)
        XCTAssertFalse(s.map(\.id).contains(s[0].keeperID))
    }

    func test_albumMember_startsUnticked_withSuffix() {
        let g = DuplicateGroup(kind: .near, members: [asset("a"), asset("b", album: true)])
        let s = Recommender.suggestions(for: [g])
        XCTAssertEqual(s.count, 1)
        XCTAssertFalse(s[0].startsTicked)
        XCTAssertEqual(s[0].reason, "Near-duplicate of a photo you're keeping · in an album")
    }

    func test_reasonCopy_exactAndNear() {
        let exact = DuplicateGroup(kind: .exact, members: [asset("a"), asset("b")])
        XCTAssertEqual(Recommender.suggestions(for: [exact])[0].reason, "Exact duplicate of a photo you're keeping")
        XCTAssertTrue(Recommender.suggestions(for: [exact])[0].startsTicked)
        let low = DuplicateGroup(kind: .near, members: [asset("a", w: 200, h: 200), asset("b")])
        XCTAssertEqual(Recommender.suggestions(for: [low])[0].reason, "Near-duplicate · lower resolution than the kept copy")
        let same = DuplicateGroup(kind: .near, members: [asset("a"), asset("b")])
        XCTAssertEqual(Recommender.suggestions(for: [same])[0].reason, "Near-duplicate of a photo you're keeping")
    }

    func test_tieBreak_isDeterministic() {
        // resolution tie -> larger file wins
        let g1 = DuplicateGroup(kind: .exact, members: [asset("a", size: 10), asset("b", size: 20)])
        XCTAssertEqual(Recommender.suggestions(for: [g1])[0].keeperID, "b")
        // size tie -> earliest date wins; nil date last
        let g2 = DuplicateGroup(kind: .exact, members: [
            asset("a", date: nil), asset("b", date: Date(timeIntervalSince1970: 5)), asset("c", date: Date(timeIntervalSince1970: 1))])
        XCTAssertEqual(Recommender.suggestions(for: [g2])[0].keeperID, "c")
        // full tie -> lowest id, regardless of member order
        let m = [asset("z"), asset("m"), asset("q")]
        XCTAssertEqual(Recommender.suggestions(for: [DuplicateGroup(kind: .exact, members: m)])[0].keeperID, "m")
        XCTAssertEqual(Recommender.suggestions(for: [DuplicateGroup(kind: .exact, members: m.reversed())])[0].keeperID, "m")
        // nil fileSize sorts below non-nil
        let g3 = DuplicateGroup(kind: .exact, members: [asset("a", size: nil), asset("b", size: 1)])
        XCTAssertEqual(Recommender.suggestions(for: [g3])[0].keeperID, "b")
    }
}
