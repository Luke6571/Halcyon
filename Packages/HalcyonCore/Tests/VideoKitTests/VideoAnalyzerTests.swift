import AVFoundation
import CoreGraphics
import XCTest
import AnalysisKit
import TestSupport
@testable import VideoKit

final class VideoAnalyzerTests: XCTestCase {
    private func clip(_ images: [CGImage], seconds: Double) async throws -> (AVURLAsset, URL) {
        let url = try await VideoFixtures.clip(of: images, seconds: seconds)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return (AVURLAsset(url: url), url)
    }

    private func signals(of images: [CGImage], seconds: Double) async throws -> VideoSignals {
        let (asset, _) = try await clip(images, seconds: seconds)
        let analyzer = VideoAnalyzer(worker: VisionWorker(), semantic: nil)
        return try await analyzer.analyse(poster: images[0], asset: asset, duration: seconds, sample: true)
    }

    func test_sampler_returnsCountFrames() async throws {
        let big = FixtureImages.checkerboard(size: 640)
        let (asset, _) = try await clip(Array(repeating: big, count: 8), seconds: 4)
        let frames = try await FrameSampler().sample(asset, count: 8, maxPixel: 512)
        XCTAssertEqual(frames.count, 8)
        XCTAssertTrue(frames.allSatisfy { max($0.width, $0.height) <= 512 })
    }

    func test_sampler_unreadable_empty() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).mp4")
        let frames = try await FrameSampler().sample(AVURLAsset(url: url), count: 8, maxPixel: 512)
        XCTAssertTrue(frames.isEmpty)
    }

    func test_sampler_timeout_returnsPromptlyWithPartialOrNone() async throws {
        let (asset, _) = try await clip(Array(repeating: FixtureImages.checkerboard(), count: 4), seconds: 4)
        let start = Date()
        let frames = try await FrameSampler().sample(asset, count: 8, maxPixel: 512, timeout: 0.0001)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertLessThan(frames.count, 8)
    }

    func test_signals_blackClip_badFrames() async throws {
        let s = try await signals(of: [FixtureImages.solid(gray: 0.02)], seconds: 2)
        XCTAssertTrue(s.sampled)
        XCTAssertEqual(s.badFrameRatio, 1.0, accuracy: 1e-9)
    }

    func test_signals_staticClip_lowChange_vsChangingClip() async throws {
        let a = FixtureImages.checkerboard(), b = FixtureImages.noisePattern(seed: 3)
        let still = try await signals(of: Array(repeating: a, count: 8), seconds: 4)
        let moving = try await signals(of: [a, b, a, b, a, b, a, b], seconds: 4)
        XCTAssertLessThan(still.change, moving.change)
        XCTAssertLessThan(still.change, 0.15)
    }

    func test_sequenceDistance_sameClipNearZero_differentClipLarger() async throws {
        let a = FixtureImages.checkerboard(), b = FixtureImages.noisePattern(seed: 3)
        let one = try await signals(of: [a, b, a, b], seconds: 4)
        let same = try await signals(of: [a, b, a, b], seconds: 4)
        let other = try await signals(of: Array(repeating: FixtureImages.gradient(), count: 4), seconds: 4)
        let dSame = try XCTUnwrap(one.sequenceDistance(to: same))
        let dOther = try XCTUnwrap(one.sequenceDistance(to: other))
        XCTAssertLessThan(dSame, 0.1)
        XCTAssertGreaterThan(dOther, dSame + 0.2)
    }

    func test_unsampled_posterOnly() async throws {
        let analyzer = VideoAnalyzer(worker: VisionWorker(), semantic: nil)
        let s = try await analyzer.analyse(poster: FixtureImages.checkerboard(), asset: nil, duration: 30, sample: false)
        XCTAssertFalse(s.sampled)
        XCTAssertNil(s.sequenceDistance(to: s))
        XCTAssertEqual(s.posterDHash, PerceptualHash.dHash(FixtureImages.checkerboard()))
    }
}
