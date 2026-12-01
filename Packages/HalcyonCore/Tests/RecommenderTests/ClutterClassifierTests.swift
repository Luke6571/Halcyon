import XCTest
import Foundation
import LibraryKit
import AnalysisKit
@testable import Recommender

final class ClutterClassifierTests: XCTestCase {
    private func asset(_ id: String, shot: Bool = false, fav: Bool = false, album: Bool = false) -> AssetInfo {
        AssetInfo(id: id, creationDate: nil, modificationDate: nil, mediaType: .image,
                  pixelWidth: 100, pixelHeight: 100, fileSize: 1,
                  isFavorite: fav, isScreenshot: shot, isInUserAlbum: album, hasAdjustments: false)
    }
    private func q(sharp: Double = 0.01, luma: Double = 0.5, dark: Double = 0, bright: Double = 0, aes: Double? = nil,
                   util: Bool? = nil, faces: Int = 0) -> QualitySignals {
        QualitySignals(sharpness: sharp, meanLuma: luma, darkFraction: dark, brightFraction: bright,
                       aesthetics: aes, isUtility: util, faceCount: faces)
    }
    private func check(_ s: QualitySignals, _ kind: ClutterKind, _ reason: String, _ ticked: Bool,
                       file: StaticString = #filePath, line: UInt = #line) {
        let c = ClutterClassifier.classify(asset("a"), s)
        XCTAssertEqual(c?.kind, kind, file: file, line: line)
        XCTAssertEqual(c?.reason, reason, file: file, line: line)
        XCTAssertEqual(c?.startsTicked, ticked, file: file, line: line)
    }

    func test_dark() { check(q(luma: 0.02, dark: 0.95), .dark, "Almost completely black", true) }
    func test_accidental() { check(q(luma: 0.07, aes: -0.8), .accidental, "Looks like an accidental shot", true) }
    func test_veryBlurry() { check(q(sharp: 0.0001, aes: -0.4), .veryBlurry, "Very blurry", true) }
    func test_screenshot() {
        let c = ClutterClassifier.classify(asset("a", shot: true), nil)
        XCTAssertEqual(c?.kind, .screenshot)
        XCTAssertEqual(c?.reason, "Screenshot")
        XCTAssertEqual(c?.startsTicked, false)
    }
    func test_utility() { check(q(util: true), .utility, "Looks like a utility photo (receipt, document, note)", false) }
    func test_blurry() { check(q(sharp: 0.001), .blurry, "Blurry", false) }
    func test_lowQuality() { check(q(aes: -0.4), .lowQuality, "Low quality", false) }
    func test_lowQuality_tickedWhenVeryLowNoFaces() {
        check(q(aes: -0.6), .lowQuality, "Low quality", true)
        check(q(aes: -0.5999), .lowQuality, "Low quality", false)
        check(q(aes: -0.8, faces: 1), .lowQuality, "Low quality", false)
    }
    func test_blurry_tickedWhenAlsoLowQualityNoFaces() {
        check(q(sharp: 0.001, aes: -0.6), .blurry, "Blurry", true)
        check(q(sharp: 0.001, aes: -0.5999), .blurry, "Blurry", false)
        check(q(sharp: 0.001, aes: -0.8, faces: 2), .blurry, "Blurry", false)
        check(q(sharp: 0.001, aes: nil), .blurry, "Blurry", false)
    }
    func test_normal_notClutter() { XCTAssertNil(ClutterClassifier.classify(asset("a"), q(aes: 0.2))) }

    func test_darkModeScreenshot_isScreenshotNotDark() {
        let c = ClutterClassifier.classify(asset("a", shot: true), q(luma: 0.02, dark: 0.95))
        XCTAssertEqual(c?.kind, .screenshot)
        XCTAssertEqual(c?.startsTicked, false)
    }
    func test_utilityNeverTicked() {
        let c = ClutterClassifier.classify(asset("a"), q(luma: 0.07, aes: -0.8, util: true))
        XCTAssertNotEqual(c?.kind, .accidental)
        XCTAssertEqual(c?.startsTicked, false)
    }
    func test_favouriteNeverClutter() {
        XCTAssertNil(ClutterClassifier.classify(asset("a", shot: true, fav: true), q(luma: 0.02, dark: 0.95)))
    }
    func test_albumPhotoUnticked_withSuffix() {
        let s = ClutterClassifier.suggestions(for: [asset("a", album: true)],
                                              quality: { _ in self.q(luma: 0.02, dark: 0.95) }, excluding: [])
        XCTAssertEqual(s[0].reason, "Almost completely black · in an album")
        XCTAssertFalse(s[0].startsTicked)
    }
    func test_nilSignals_notClutter_exceptScreenshot() {
        let s = ClutterClassifier.suggestions(for: [asset("a"), asset("b", shot: true)],
                                              quality: { _ in nil }, excluding: [])
        XCTAssertEqual(s.map(\.id), ["b"])
    }
    func test_excludedIDs_skipped() {
        let s = ClutterClassifier.suggestions(for: [asset("a", shot: true), asset("b", shot: true)],
                                              quality: { _ in nil }, excluding: ["a"])
        XCTAssertEqual(s.map(\.id), ["b"])
    }
    func test_eachClutterHasOwnGroup_noKeeper() {
        let s = ClutterClassifier.suggestions(for: [asset("a", shot: true), asset("b", shot: true)],
                                              quality: { _ in nil }, excluding: [])
        XCTAssertNotEqual(s[0].groupID, s[1].groupID)
        XCTAssertTrue(s.allSatisfy { $0.keeperID == nil })
        XCTAssertEqual(s[0].kind, .clutter(.screenshot))
    }

    // Tightened ticked rules (final review I2)
    func test_smoothCleanPhoto_notTickedVeryBlurry() {
        check(q(sharp: 0.0003, aes: -0.45), .blurry, "Blurry", false)
    }
    func test_veryBlurry_boundaries() {
        check(q(sharp: 0.00019, aes: -0.31), .veryBlurry, "Very blurry", true)
        check(q(sharp: 0.0002, aes: -0.31), .blurry, "Blurry", false)
        check(q(sharp: 0.0001, aes: -0.3), .blurry, "Blurry", false)
    }
    func test_nilAesthetics_notTickedVeryBlurry() {
        check(q(sharp: 0.0001, aes: nil), .blurry, "Blurry", false)
    }
    func test_nightPhoto_notAccidental() {
        check(q(sharp: 0.001, luma: 0.107, aes: -0.56), .blurry, "Blurry", false)
    }
    func test_accidental_darkBoundary() {
        check(q(luma: 0.079, aes: -0.6), .accidental, "Looks like an accidental shot", true)
        check(q(luma: 0.08, aes: -0.6), .lowQuality, "Low quality", true)  // ticked as very low quality
    }
    func test_accidental_notUsingBlurrySharpness() {
        // sharpness between veryBlurry and blurry thresholds, normal luma: not accidental.
        check(q(sharp: 0.001, aes: -0.9), .blurry, "Blurry", true)
    }
    func test_fireworks_notDark() {
        let c = ClutterClassifier.classify(asset("a"), q(luma: 0.03, dark: 0.95, bright: 0.01))
        XCTAssertNil(c)  // bright spots on black are not "almost completely black"; continues down the list
        check(q(luma: 0.03, dark: 0.95, bright: 0.001), .dark, "Almost completely black", true)
    }

    func test_precedence_darkBeatsAccidentalAndVeryBlurry() {
        check(q(sharp: 0.0001, luma: 0.02, dark: 0.95, aes: -0.9), .dark, "Almost completely black", true)
    }
    func test_precedence_accidentalBeatsVeryBlurry() {
        check(q(sharp: 0.0001, luma: 0.1, aes: -0.9), .accidental, "Looks like an accidental shot", true)
    }

    // MARK: Semantic rules
    private func sem(_ c: SemanticCategory?, _ p: Double, black: Double = 0) -> SemanticMatch {
        SemanticMatch(category: c, probability: p, blackProbability: black)
    }
    private func checkSem(_ s: QualitySignals?, _ m: SemanticMatch, _ kind: ClutterKind?, _ reason: String = "",
                          _ ticked: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let c = ClutterClassifier.classify(asset("a"), s, semantic: m)
        XCTAssertEqual(c?.kind, kind, file: file, line: line)
        if kind != nil {
            XCTAssertEqual(c?.reason, reason, file: file, line: line)
            XCTAssertEqual(c?.startsTicked, ticked, file: file, line: line)
        }
    }

    func test_screen_tickedWhenStrongNoFaces() {
        checkSem(q(), sem(.screen, 0.9), .screen, "Photo of a screen", true)
        checkSem(q(faces: 1), sem(.screen, 0.9), .screen, "Photo of a screen", false)
        checkSem(q(), sem(.screen, 0.7), .screen, "Photo of a screen", true)
        checkSem(q(), sem(.screen, 0.6), .screen, "Photo of a screen", false)
    }
    func test_plainSurface_tickNeedsLowAesthetics() {
        checkSem(q(aes: -0.2), sem(.plainSurface, 0.9), .plainSurface, "Plain surface", true)
        checkSem(q(aes: 0.2), sem(.plainSurface, 0.9), .plainSurface, "Plain surface", true)
        checkSem(q(aes: 0.3), sem(.plainSurface, 0.9), .plainSurface, "Plain surface", false)
        checkSem(q(), sem(.plainSurface, 0.9), .plainSurface, "Plain surface", false)
        checkSem(q(aes: -0.2, faces: 1), sem(.plainSurface, 0.9), .plainSurface, "Plain surface", false)
        checkSem(q(aes: -0.2), sem(.plainSurface, 0.7), .plainSurface, "Plain surface", true)
        checkSem(q(aes: -0.2), sem(.plainSurface, 0.6), .plainSurface, "Plain surface", false)
    }
    func test_food_onlyWhenMediocre() {
        checkSem(q(aes: 0.5), sem(.food, 0.8), nil)
        checkSem(q(), sem(.food, 0.8), nil)
        checkSem(q(aes: 0.1), sem(.food, 0.8), .food, "Food photo", false)
        checkSem(q(aes: -0.1), sem(.food, 0.8), .food, "Food photo", true)
        checkSem(q(aes: -0.1, faces: 1), sem(.food, 0.8), .food, "Food photo", false)
    }
    func test_scenery_onlyWhenBelowZero() {
        checkSem(q(aes: 0.1), sem(.scenery, 0.8), nil)
        checkSem(q(aes: -0.1), sem(.scenery, 0.8), .scenery, "Scenery shot", false)
        checkSem(q(aes: -0.3), sem(.scenery, 0.8), .scenery, "Scenery shot", true)
        checkSem(q(aes: -0.4, faces: 1), sem(.scenery, 0.8), .scenery, "Scenery shot", false)
    }
    func test_savedImage_tickedWhenStrongNoFaces() {
        checkSem(q(), sem(.savedImage, 0.7), .savedImage, "Saved image (wallpaper, meme, graphic)", true)
        checkSem(q(), sem(.savedImage, 0.6999), .savedImage, "Saved image (wallpaper, meme, graphic)", false)
        checkSem(q(faces: 1), sem(.savedImage, 0.9), .savedImage, "Saved image (wallpaper, meme, graphic)", false)
    }
    func test_otherCategories_reasonsAndMaybe() {
        checkSem(q(), sem(.receipt, 0.6), .receipt, "Receipt")
        checkSem(q(), sem(.document, 0.6), .document, "Document")
        checkSem(q(), sem(.note, 0.6), .note, "Whiteboard or handwritten note")
        checkSem(q(), sem(.ticketSign, 0.6), .ticketSign, "Ticket or sign")
        checkSem(q(), sem(.savedImage, 0.6), .savedImage, "Saved image (wallpaper, meme, graphic)")
    }
    func test_black_newRule() {
        checkSem(q(luma: 0.10), sem(nil, 0, black: 0.9), .dark, "Almost completely black", true)
        checkSem(q(luma: 0.2), sem(nil, 0, black: 0.9), nil)
        checkSem(q(luma: 0.10), sem(nil, 0, black: 0.7), nil)
    }
    func test_black_semanticRoute_notWithFaces() {
        checkSem(q(luma: 0.10, faces: 1), sem(nil, 0, black: 0.9), nil)
    }
    func test_black_semanticRoute_notWithBrightSpots() {
        checkSem(q(luma: 0.10, bright: 0.05), sem(nil, 0, black: 0.9), nil)
    }
    func test_black_semanticRoute_fewBrightPixelsNoFaces_dark() {
        checkSem(q(luma: 0.10, bright: 0.01), sem(nil, 0, black: 0.9), .dark, "Almost completely black", true)
    }
    func test_boundary_blackAtExactlyPointEight() {
        checkSem(q(luma: 0.10), sem(nil, 0, black: 0.80), .dark, "Almost completely black", true)
    }
    func test_boundary_screenTickAtExactly070() {
        checkSem(q(), sem(.screen, 0.70), .screen, "Photo of a screen", true)
        checkSem(q(), sem(.screen, 0.6999), .screen, "Photo of a screen", false)
    }
    func test_boundary_semanticMaybeAtExactlyHalf() {
        checkSem(q(), sem(.receipt, 0.50), .receipt, "Receipt", false)
        checkSem(q(), sem(.receipt, 0.4999), nil)
    }

    func test_semantic_beatsUtility_losesToVeryBlurry() {
        checkSem(q(util: true), sem(.receipt, 0.7), .receipt, "Receipt")
        checkSem(q(sharp: 0.0001, aes: -0.4), sem(.receipt, 0.9), .veryBlurry, "Very blurry", true)
    }
    func test_semantic_losesToScreenshotFlag() {
        let c = ClutterClassifier.classify(asset("a", shot: true), q(), semantic: sem(.receipt, 0.9))
        XCTAssertEqual(c?.kind, .screenshot)
    }
    func test_nilQuality_noSemantic() {
        checkSem(nil, sem(.screen, 0.95), nil)
    }
    func test_album_neverTicked() {
        let a = asset("a", album: true)
        let out = ClutterClassifier.suggestions(
            for: [a], quality: { _ in self.q() }, semantic: { _ in self.sem(.screen, 0.95) }, excluding: [])
        XCTAssertEqual(out.count, 1)
        XCTAssertFalse(out[0].startsTicked)
        XCTAssertEqual(out[0].reason, "Photo of a screen · in an album")
    }
    func test_nilSemantic_matchesPreviousBehaviour() {
        let out = ClutterClassifier.suggestions(for: [asset("a")], quality: { _ in self.q(sharp: 0.001) }, excluding: [])
        XCTAssertEqual(out.first?.kind, .clutter(.blurry))
    }
}
