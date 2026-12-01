@preconcurrency import AVFoundation
import AnalysisKit
import CoreGraphics
import Foundation
import Recommender

/// Turns a poster frame (and optionally sampled frames) into `VideoSignals`.
public struct VideoAnalyzer: Sendable {
    public static let frameMaxPixel = 256
    private let worker: VisionWorker
    private let semantic: SemanticClassifier?
    private let sampler: FrameSampler

    public init(worker: VisionWorker, semantic: SemanticClassifier?, sampler: FrameSampler = FrameSampler()) {
        self.worker = worker; self.semantic = semantic; self.sampler = sampler
    }

    /// 4 frames for every clip (`framesShort` under 3 s, `framesLong` otherwise).
    public static func frameCount(forDuration duration: TimeInterval) -> Int {
        duration < 3 ? VideoThresholds.framesShort : VideoThresholds.framesLong
    }

    /// Poster-only signals (no frames).
    public func analysePoster(_ poster: CGImage, duration: TimeInterval) async throws -> VideoSignals {
        let p = try await worker.analyse(poster)
        return VideoSignals(duration: duration, posterDHash: p.dHash, posterPrint: p.featurePrint, frames: [],
                            posterQuality: p.quality)
    }

    /// A sample that times out or is unreadable is discarded: `sampled` is false and `sampleIncomplete` is true
    /// (callers must not cache such signals as a complete result). Cancellation throws.
    /// `asset` is only used when `sample` is true; a nil or unreadable asset yields unsampled signals.
    public func analyse(poster: CGImage, asset: AVAsset?, duration: TimeInterval, sample: Bool,
                        timeout: TimeInterval = VideoThresholds.timeout) async throws -> VideoSignals {
        let base = try await analysePoster(poster, duration: duration)
        guard sample, let asset else { return base }
        return try await sampleFrames(into: base, asset: asset, timeout: timeout)
    }

    /// Adds sampled frames to poster-only signals (same rules as `analyse`).
    public func sampleFrames(into base: VideoSignals, asset: AVAsset,
                             timeout: TimeInterval = VideoThresholds.timeout) async throws -> VideoSignals {
        var out = base
        let sampled = try await sampler.sample(asset, count: Self.frameCount(forDuration: base.duration),
                                              maxPixel: Self.frameMaxPixel, timeout: timeout)
        out.sampleIncomplete = !sampled.complete
        out.sampleUnreadable = sampled.unreadable
        let images = sampled.complete ? sampled.frames : []
        out.frames = try await withThrowingTaskGroup(of: (Int, VideoFrameSignals).self) { group in
            for (i, image) in images.enumerated() {
                group.addTask { (i, try await frameSignals(image)) }
            }
            var res: [(Int, VideoFrameSignals)] = []
            for try await r in group { res.append(r) }
            return res.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return out
    }

    private func frameSignals(_ image: CGImage) async throws -> VideoFrameSignals {
        let a = try await worker.analyse(image)
        var black: Double?, plain: Double?
        if let semantic, let embedding = try await worker.embed(image), let m = semantic.classify(embedding) {
            black = m.blackProbability; plain = m.plainProbability
        }
        return VideoFrameSignals(quality: a.quality, print: a.featurePrint, blackProbability: black, plainProbability: plain)
    }
}
