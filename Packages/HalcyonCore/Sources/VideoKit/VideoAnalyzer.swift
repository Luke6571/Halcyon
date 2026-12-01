@preconcurrency import AVFoundation
import AnalysisKit
import CoreGraphics
import Foundation
import Recommender

/// Turns a poster frame (and optionally sampled frames) into `VideoSignals`.
public struct VideoAnalyzer: Sendable {
    public static let frameMaxPixel = 512
    private let worker: VisionWorker
    private let semantic: SemanticClassifier?
    private let sampler: FrameSampler

    public init(worker: VisionWorker, semantic: SemanticClassifier?, sampler: FrameSampler = FrameSampler()) {
        self.worker = worker; self.semantic = semantic; self.sampler = sampler
    }

    /// 8 frames, 6 for clips under 3 s.
    public static func frameCount(forDuration duration: TimeInterval) -> Int { duration < 3 ? 6 : 8 }

    /// A sample that times out or is unreadable is discarded: `sampled` is false and `sampleIncomplete` is true
    /// (callers must not cache such signals as a complete result). Cancellation throws.
    /// `asset` is only used when `sample` is true; a nil or unreadable asset yields unsampled signals.
    public func analyse(poster: CGImage, asset: AVAsset?, duration: TimeInterval, sample: Bool,
                        timeout: TimeInterval = 60) async throws -> VideoSignals {
        let p = try await worker.analyse(poster)
        var frames: [VideoFrameSignals] = []
        var incomplete = false, unreadable = false
        if sample, let asset {
            let sampled = try await sampler.sample(asset, count: Self.frameCount(forDuration: duration),
                                                  maxPixel: Self.frameMaxPixel, timeout: timeout)
            incomplete = !sampled.complete
            unreadable = sampled.unreadable
            let images = sampled.complete ? sampled.frames : []
            frames = try await withThrowingTaskGroup(of: (Int, VideoFrameSignals).self) { group in
                for (i, image) in images.enumerated() {
                    group.addTask { (i, try await frameSignals(image)) }
                }
                var out: [(Int, VideoFrameSignals)] = []
                for try await r in group { out.append(r) }
                return out.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
        return VideoSignals(duration: duration, posterDHash: p.dHash, posterPrint: p.featurePrint, frames: frames, sampleIncomplete: incomplete,
                            sampleUnreadable: unreadable)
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
