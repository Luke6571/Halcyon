import XCTest
import TestSupport
@testable import AnalysisKit

final class PerceptualHashTests: XCTestCase {
    private let photo = FixtureImages.noisePattern(size: 512, seed: 7)

    func test_identical_hammingZero() {
        let a = PerceptualHash.dHash(photo)
        let b = PerceptualHash.dHash(photo)
        XCTAssertEqual(PerceptualHash.hamming(a, b), 0)
    }

    func test_resizedHalf_hammingAtMost4() {
        let half = FixtureImages.resized(photo, to: CGSize(width: 256, height: 256))
        let d = PerceptualHash.hamming(PerceptualHash.dHash(photo), PerceptualHash.dHash(half))
        XCTAssertLessThanOrEqual(d, 4)
    }

    func test_jpegQuality50_hammingAtMost6() {
        let jpeg = FixtureImages.jpegRoundTrip(photo, quality: 0.5)
        let d = PerceptualHash.hamming(PerceptualHash.dHash(photo), PerceptualHash.dHash(jpeg))
        XCTAssertLessThanOrEqual(d, 6)
    }

    func test_gradientVsCheckerboard_hammingAtLeast20() {
        let d = PerceptualHash.hamming(PerceptualHash.dHash(FixtureImages.gradient()),
                                       PerceptualHash.dHash(FixtureImages.checkerboard()))
        XCTAssertGreaterThanOrEqual(d, 20)
    }
}
