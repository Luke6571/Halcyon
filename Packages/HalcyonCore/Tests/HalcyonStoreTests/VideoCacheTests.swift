import AnalysisKit
import Foundation
import XCTest
import HalcyonStore
import VideoKit

final class VideoCacheTests: XCTestCase {
    private func signals() -> VideoSignals {
        let floats: [Float] = [0, 0.5, 1, 1.5]
        let fp = FeaturePrint(data: floats.withUnsafeBufferPointer { Data(buffer: $0) }, elementCount: 4)
        let q = QualitySignals(sharpness: 0.01, meanLuma: 0.5, darkFraction: 0, brightFraction: 0, faceCount: 1)
        return VideoSignals(duration: 12.5, posterDHash: 0x8000_0000_0000_0001, posterPrint: fp,
                            frames: [VideoFrameSignals(quality: q, print: fp, blackProbability: 0.1, plainProbability: nil)])
    }

    func test_cache_roundTrip_andInvalidation() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        let mod = Date(timeIntervalSince1970: 1000)
        let s = signals()
        try await cache.upsertVideoAsync(assetID: "v", modificationDate: mod, s)
        let back = try await cache.fetchVideoAsync(assetID: "v", modificationDate: mod)
        XCTAssertEqual(back, s)
        let missing = try await cache.fetchVideoAsync(assetID: "other", modificationDate: mod)
        XCTAssertNil(missing)
        let stale = try await cache.fetchVideoAsync(assetID: "v", modificationDate: Date(timeIntervalSince1970: 2000))
        XCTAssertNil(stale)
        // A different revision is a miss.
        let wrong = try await cache.fetchVideoBlobAsync(assetID: "v", modificationDate: mod, revision: VideoSignals.revision + 1)
        XCTAssertNil(wrong)
        // Corrupt blob is a miss, not a throw.
        try await cache.upsertVideoBlobAsync(assetID: "v", modificationDate: mod, revision: VideoSignals.revision, Data([1, 2]))
        let corrupt = try await cache.fetchVideoAsync(assetID: "v", modificationDate: mod)
        XCTAssertNil(corrupt)
    }
}
