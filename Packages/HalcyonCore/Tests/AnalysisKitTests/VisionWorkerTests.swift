import CoreGraphics
import XCTest
import TestSupport
@testable import AnalysisKit

final class VisionWorkerTests: XCTestCase {
    func test_matchesFeaturePrinterAndDHash() async throws {
        let image = FixtureImages.noisePattern(seed: 1)
        let worker = VisionWorker()
        let out = try await worker.analyse(image)
        let direct = try FeaturePrinter().featurePrint(for: image)
        XCTAssertEqual(out.featurePrint.elementCount, direct.elementCount)
        XCTAssertEqual(out.featurePrint.distance(to: direct), 0, accuracy: 1e-5)
        XCTAssertEqual(out.dHash, PerceptualHash.dHash(image))
    }

    func test_qualityMatchesAnalyzer() async throws {
        let image = FixtureImages.noisePattern(seed: 1)
        let worker = VisionWorker()
        let expected = QualityAnalyzer().signals(for: image)
        let out = try await worker.analyse(image)
        XCTAssertEqual(out.quality.sharpness, expected.sharpness, accuracy: 1e-9)
        let q = try await worker.quality(image)
        XCTAssertEqual(q.sharpness, expected.sharpness, accuracy: 1e-9)
        XCTAssertEqual(q.meanLuma, expected.meanLuma, accuracy: 1e-9)
    }

    func test_manyConcurrentCalls_complete() async throws {
        let images = [FixtureImages.noisePattern(seed: 1), FixtureImages.checkerboard(), FixtureImages.gradient()]
        let worker = VisionWorker(maxConcurrent: 4)
        let count = try await withTimeout(30) { () -> Int in
            try await withThrowingTaskGroup(of: Int.self) { group in
                for i in 0..<32 {
                    let image = images[i % images.count]
                    group.addTask { _ = try await worker.analyse(image); return 1 }
                }
                return try await group.reduce(0, +)
            }
        }
        XCTAssertEqual(count, 32)
    }

    func test_cancelledCalls_endWithResultOrCancellation() async throws {
        let image = FixtureImages.noisePattern(seed: 1)
        let worker = VisionWorker(maxConcurrent: 1)
        let (done, cancelled) = try await withTimeout(30) { () -> (Int, Int) in
            let tasks = (0..<16).map { _ in Task { try await worker.analyse(image) } }
            for t in tasks { t.cancel() }
            var done = 0, cancelled = 0
            for t in tasks {
                do { _ = try await t.value; done += 1 } catch is CancellationError { cancelled += 1 }
            }
            return (done, cancelled)
        }
        XCTAssertEqual(done + cancelled, 16)
        XCTAssertGreaterThan(cancelled, 0)
    }
}
