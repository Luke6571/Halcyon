import XCTest
import AnalysisKit
import LibraryKit
@testable import Recommender

final class DeleteLikelihoodTests: XCTestCase {
    private func asset(_ id: String, album: Bool = false) -> AssetInfo {
        AssetInfo(id: id, creationDate: nil, modificationDate: nil, mediaType: .image, pixelWidth: 100, pixelHeight: 100,
                  fileSize: 1, isFavorite: false, isScreenshot: false, isInUserAlbum: album, hasAdjustments: false)
    }
    private func sug(_ kind: SuggestionKind, reason: String = "r", ticked: Bool = false, album: Bool = false) -> Suggestion {
        Suggestion(id: "a", asset: asset("a", album: album), groupID: UUID(), keeperID: nil, reason: reason,
                   startsTicked: ticked, kind: kind)
    }
    private func q(aes: Double? = nil, faces: Int = 0) -> QualitySignals {
        QualitySignals(sharpness: 0.01, meanLuma: 0.5, darkFraction: 0, brightFraction: 0, aesthetics: aes, faceCount: faces)
    }
    private func score(_ s: Suggestion, _ q: QualitySignals? = nil, semantic: SemanticMatch? = nil, learned: Double? = nil) -> Double {
        DeleteLikelihood.score(s, quality: q, semantic: semantic, learned: learned)
    }

    func test_strongRulesOutrankWeakOnes() {
        XCTAssertGreaterThan(score(sug(.clutter(.dark))), score(sug(.clutter(.blurry))))
        XCTAssertGreaterThan(score(sug(.exactDuplicate)), score(sug(.nearDuplicate)))
        XCTAssertGreaterThan(score(sug(.clutter(.savedImage))), score(sug(.clutter(.document))))
    }

    func test_surerSemanticMatch_scoresHigher() {
        let s = sug(.clutter(.screen))
        let sure = SemanticMatch(category: .screen, probability: 0.95, blackProbability: 0)
        let unsure = SemanticMatch(category: .screen, probability: 0.55, blackProbability: 0)
        XCTAssertGreaterThan(score(s, q(), semantic: sure), score(s, q(), semantic: unsure))
    }

    func test_lowerQuality_scoresHigher() {
        let s = sug(.clutter(.lowQuality))
        XCTAssertGreaterThan(score(s, q(aes: -0.8)), score(s, q(aes: -0.35)))
    }

    func test_facesAndAlbum_scoreLower() {
        XCTAssertLessThan(score(sug(.clutter(.food)), q(faces: 1)), score(sug(.clutter(.food)), q()))
        XCTAssertLessThan(score(sug(.clutter(.food), album: true)), score(sug(.clutter(.food))))
    }

    func test_habit_scoresHigher() {
        XCTAssertGreaterThan(score(sug(.clutter(.food), reason: "Food photo · you usually remove these")),
                             score(sug(.clutter(.food), reason: "Food photo")))
    }

    func test_learnedTaste_dominates() {
        // You usually remove photos like the document and keep photos like the saved image.
        XCTAssertGreaterThan(score(sug(.clutter(.document)), learned: 0.95),
                             score(sug(.clutter(.savedImage)), learned: 0.1))
    }

    func test_scoreStaysBetweenZeroAndOne() {
        for k in ClutterKind.allCases {
            for s in [score(sug(.clutter(k), reason: "x · you usually remove these"), q(aes: -1), learned: 1),
                      score(sug(.clutter(k), album: true), q(aes: 1, faces: 3), learned: 0)] {
                XCTAssertTrue((0...1).contains(s), "\(k): \(s)")
            }
        }
    }
}
