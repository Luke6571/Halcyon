import XCTest
import TestSupport
@testable import AnalysisKit

final class FeaturePrinterTests: XCTestCase {
    private let printer = FeaturePrinter()

    func test_jpegRoundTrip_distanceBelowThreshold() throws {
        let original = FixtureImages.noisePattern(seed: 1)
        let compressed = FixtureImages.jpegRoundTrip(original, quality: 0.5)
        let d = try printer.featurePrint(for: original).distance(to: printer.featurePrint(for: compressed))
        XCTAssertLessThan(d, Thresholds.nearDuplicateDistance)
    }

    func test_unrelatedImages_distanceAboveThreshold() throws {
        let a = try printer.featurePrint(for: FixtureImages.noisePattern(seed: 1))
        let b = try printer.featurePrint(for: FixtureImages.noisePattern(seed: 2))
        let c = try printer.featurePrint(for: FixtureImages.checkerboard())
        let g = try printer.featurePrint(for: FixtureImages.gradient())
        XCTAssertGreaterThan(a.distance(to: b), Thresholds.nearDuplicateDistance)
        XCTAssertGreaterThan(c.distance(to: g), Thresholds.nearDuplicateDistance)
    }

    func test_distanceIsSymmetric() throws {
        let a = try printer.featurePrint(for: FixtureImages.noisePattern(seed: 1))
        let b = try printer.featurePrint(for: FixtureImages.noisePattern(seed: 2))
        XCTAssertEqual(a.distance(to: b), b.distance(to: a), accuracy: 1e-5)
    }

    func test_roundTripsThroughData() throws {
        let a = try printer.featurePrint(for: FixtureImages.noisePattern(seed: 1))
        let b = try printer.featurePrint(for: FixtureImages.noisePattern(seed: 2))
        let a2 = FeaturePrint(data: a.data, elementCount: a.elementCount)
        let b2 = FeaturePrint(data: b.data, elementCount: b.elementCount)
        XCTAssertEqual(a2, a)
        XCTAssertEqual(a2.distance(to: b2), a.distance(to: b), accuracy: 1e-6)
    }
}
