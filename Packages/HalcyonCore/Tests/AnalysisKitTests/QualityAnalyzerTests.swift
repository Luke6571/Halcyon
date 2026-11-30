import CoreGraphics
import XCTest
import TestSupport
@testable import AnalysisKit

final class QualityAnalyzerTests: XCTestCase {
    private let analyzer = QualityAnalyzer()

    func test_sharpness_checkerboardSharperThanBlurred() {
        let sharp = analyzer.signals(for: FixtureImages.checkerboard()).sharpness
        let soft = analyzer.signals(for: FixtureImages.blurred(FixtureImages.checkerboard(), radius: 4)).sharpness
        XCTAssertGreaterThan(sharp, 3 * soft)
    }

    func test_exposure_black() {
        let s = analyzer.signals(for: FixtureImages.solid(gray: 0))
        XCTAssertLessThan(s.meanLuma, 0.01)
        XCTAssertGreaterThan(s.darkFraction, 0.99)
        XCTAssertEqual(s.brightFraction, 0)
    }

    func test_exposure_white() {
        let s = analyzer.signals(for: FixtureImages.solid(gray: 1))
        XCTAssertGreaterThan(s.brightFraction, 0.99)
        XCTAssertEqual(s.darkFraction, 0)
    }

    func test_sharpness_scaleInvariant() {
        let base = FixtureImages.noisePattern(size: 512)
        let big = FixtureImages.resized(base, to: CGSize(width: 1024, height: 1024))
        let a = analyzer.signals(for: base).sharpness
        let b = analyzer.signals(for: big).sharpness
        XCTAssertGreaterThan(a, 0)
        XCTAssertLessThan(max(a, b) / min(a, b), 2)
    }

    func test_noFaces_onNoise() {
        let s = analyzer.signals(for: FixtureImages.noisePattern())
        XCTAssertEqual(s.faceCount, 0)
        XCTAssertNil(s.faceQuality)
        XCTAssertEqual(s.eyesClosedCount, 0)
    }

    func test_aesthetics_inRange() throws {
        for image in [FixtureImages.gradient(), FixtureImages.noisePattern()] {
            let s = analyzer.signals(for: image)
            let a = try XCTUnwrap(s.aesthetics, "aesthetics request produced no result")
            XCTAssertTrue((-1.0...1.0).contains(a))
            XCTAssertNotNil(s.isUtility)
        }
    }

    func test_eyeOpenness_ratio() {
        func box(_ w: Double, _ h: Double) -> [CGPoint] {
            [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)]
        }
        XCTAssertEqual(EyeOpenness.ratio(box(10, 1)), 0.1, accuracy: 1e-9)
        XCTAssertEqual(EyeOpenness.ratio(box(10, 5)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(EyeOpenness.ratio([CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 1)]), 0)
        XCTAssertEqual(EyeOpenness.ratio([]), 0)
    }

    func test_isClosed_bothEyesRequired() {
        let closed = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 1)]
        let open = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 5)]
        XCTAssertFalse(EyeOpenness.isClosed(left: open, right: closed))
        XCTAssertFalse(EyeOpenness.isClosed(left: closed, right: open))
        XCTAssertTrue(EyeOpenness.isClosed(left: closed, right: closed))
    }
}
