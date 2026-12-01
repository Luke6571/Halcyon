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
        // Stretch to >= 16 frames so every sampled time lands on its own source frame (the generator fails
        // when two requests hit the same frame of a very low frame-rate fixture).
        let reps = max(1, 16 / images.count)
        let (asset, _) = try await clip(images.flatMap { Array(repeating: $0, count: reps) }, seconds: seconds)
        let analyzer = VideoAnalyzer(worker: VisionWorker(), semantic: nil)
        return try await analyzer.analyse(poster: images[0], asset: asset, duration: seconds, sample: true)
    }

    func test_sampler_returnsCountFrames() async throws {
        let big = FixtureImages.checkerboard(size: 640)
        let (asset, _) = try await clip(Array(repeating: big, count: 8), seconds: 4)
        let frames = try await FrameSampler().sample(asset, count: 8, maxPixel: 512).frames
        XCTAssertEqual(frames.count, 8)
        XCTAssertTrue(frames.allSatisfy { max($0.width, $0.height) <= 512 })
    }

    func test_analyzer_fourFrames_256px_andPosterQuality() async throws {
        XCTAssertEqual(VideoAnalyzer.frameMaxPixel, 256)
        XCTAssertEqual(VideoAnalyzer.frameCount(forDuration: 2), 4)
        XCTAssertEqual(VideoAnalyzer.frameCount(forDuration: 60), 4)
        XCTAssertEqual(VideoSignals.revision, 3)
        let s = try await signals(of: [FixtureImages.checkerboard(size: 640)], seconds: 4)
        XCTAssertEqual(s.frames.count, 4)
        XCTAssertNotNil(s.posterQuality)
        let (asset, _) = try await clip(Array(repeating: FixtureImages.checkerboard(size: 640), count: 16), seconds: 4)
        let frames = try await FrameSampler().sample(asset, count: 4, maxPixel: VideoAnalyzer.frameMaxPixel).frames
        XCTAssertEqual(frames.count, 4)
        XCTAssertTrue(frames.allSatisfy { max($0.width, $0.height) <= 256 })
    }

    func test_sampler_unreadable_empty() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).mp4")
        let frames = try await FrameSampler().sample(AVURLAsset(url: url), count: 8, maxPixel: 512).frames
        XCTAssertTrue(frames.isEmpty)
    }

    func test_sampler_timeout_returnsPromptlyWithPartialOrNone() async throws {
        let (asset, _) = try await clip(Array(repeating: FixtureImages.checkerboard(), count: 4), seconds: 4)
        let start = Date()
        let frames = try await FrameSampler().sample(asset, count: 8, maxPixel: 512, timeout: 0.0001).frames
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

    func test_badFrames_wellLitClip_none_dimFrame_notBad() async throws {
        let s = try await signals(of: Array(repeating: FixtureImages.noisePattern(seed: 5), count: 4), seconds: 2)
        XCTAssertTrue(s.sampled)
        XCTAssertEqual(s.badFrameRatio, 0, accuracy: 1e-9)
        // Dim but not dark enough for the photo dark rule: meanLuma < 0.06 yet darkFraction < 0.9.
        let q = QualitySignals(sharpness: 0.01, meanLuma: 0.03, darkFraction: 0.5, brightFraction: 0)
        let f = VideoFrameSignals(quality: q, print: s.posterPrint, blackProbability: nil, plainProbability: nil)
        XCTAssertFalse(f.isBad)
    }

    func test_sampler_cancelled_throws() async throws {
        let (asset, _) = try await clip(Array(repeating: FixtureImages.checkerboard(), count: 8), seconds: 4)
        let task = Task { try await FrameSampler().sample(asset, count: 8, maxPixel: 512) }
        try await Task.sleep(for: .milliseconds(1))
        task.cancel()
        do { _ = try await task.value; XCTFail("expected CancellationError") } catch is CancellationError {}
    }

    func test_sampler_timeout_isIncomplete_andAnalyzerTreatsAsUnsampled() async throws {
        let (asset, _) = try await clip(Array(repeating: FixtureImages.checkerboard(), count: 8), seconds: 4)
        let r = try await FrameSampler().sample(asset, count: 8, maxPixel: 512, timeout: 0.0001)
        XCTAssertFalse(r.complete)
        let analyzer = VideoAnalyzer(worker: VisionWorker(), semantic: nil)
        let s = try await analyzer.analyse(poster: FixtureImages.checkerboard(), asset: asset, duration: 4,
                                           sample: true, timeout: 0.0001)
        XCTAssertFalse(s.sampled)
        XCTAssertTrue(s.sampleIncomplete)
        let ok = try await analyzer.analyse(poster: FixtureImages.checkerboard(), asset: nil, duration: 4, sample: false)
        XCTAssertFalse(ok.sampleIncomplete)
    }

    func test_unreadable_vs_timedOut_distinguished() async throws {
        let missing = AVURLAsset(url: FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).mp4"))
        let gone = try await FrameSampler().sample(missing, count: 8, maxPixel: 512)
        XCTAssertTrue(gone.unreadable)
        XCTAssertFalse(gone.complete)
        let (asset, _) = try await clip(Array(repeating: FixtureImages.checkerboard(), count: 8), seconds: 4)
        let slow = try await FrameSampler().sample(asset, count: 8, maxPixel: 512, timeout: 0.0001)
        XCTAssertFalse(slow.unreadable)
        let analyzer = VideoAnalyzer(worker: VisionWorker(), semantic: nil)
        let s = try await analyzer.analyse(poster: FixtureImages.checkerboard(), asset: missing, duration: 4, sample: true)
        XCTAssertTrue(s.sampleUnreadable)
        XCTAssertFalse(s.sampled)
        let t = try await analyzer.analyse(poster: FixtureImages.checkerboard(), asset: asset, duration: 4,
                                           sample: true, timeout: 0.0001)
        XCTAssertFalse(t.sampleUnreadable)
        XCTAssertTrue(t.sampleIncomplete)
    }

    func test_signals_decodeWithoutUnreadableKey() throws {
        let s = VideoSignals(duration: 1, posterDHash: 1, posterPrint: FeaturePrint(data: Data(), elementCount: 0), frames: [],
                             sampleUnreadable: true)
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(VideoSignals.self, from: data), s)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "sampleUnreadable")
        let old = try JSONDecoder().decode(VideoSignals.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(old.sampleUnreadable)
    }

    func test_sequenceDistance_differentLengths_isSymmetric() async throws {
        let a = FixtureImages.checkerboard(), b = FixtureImages.noisePattern(seed: 3)
        let short = try await signals(of: [a, a, a, a], seconds: 2)
        let long = try await signals(of: [a, a, a, a, b, b, b, b], seconds: 4)
        let d1 = try XCTUnwrap(short.sequenceDistance(to: long))
        let d2 = try XCTUnwrap(long.sequenceDistance(to: short))
        XCTAssertEqual(d1, d2, accuracy: 1e-5)
        // short's frames all have a match in long, but long's b frames do not: the max exposes that.
        XCTAssertGreaterThan(d1, Thresholds.nearDuplicateDistance)
    }
}
