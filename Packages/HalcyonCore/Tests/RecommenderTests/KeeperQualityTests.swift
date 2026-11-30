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
    private func sig(sharp: Double = 0.01, dark: Double = 0, bright: Double = 0, eyes: Int = 0) -> QualitySignals {
        QualitySignals(sharpness: sharp, meanLuma: 0.5, darkFraction: dark, brightFraction: bright,
                       faceCount: 1, faceQuality: 0.5, eyesClosedCount: eyes)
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
}
