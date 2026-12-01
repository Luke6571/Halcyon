import AnalysisKit
import Foundation
import HalcyonStore
import Recommender

public struct VideoFrameSignals: Sendable, Hashable, Codable {
    public var quality: QualitySignals
    public var print: FeaturePrint
    /// MobileCLIP `black` probability; nil without an embedder / semantic classifier.
    public var blackProbability: Double?
    public var plainProbability: Double?

    public init(quality: QualitySignals, print: FeaturePrint, blackProbability: Double?, plainProbability: Double?) {
        self.quality = quality; self.print = print
        self.blackProbability = blackProbability; self.plainProbability = plainProbability
    }

    /// Dark (the photo dark rule), very blurry, or MobileCLIP black / plain surface at the semantic cut-off.
    public var isBad: Bool {
        let q = quality
        let dark = QualityThresholds.isDark(q)
        let blurry = q.sharpness < QualityThresholds.veryBlurrySharpness
        let semantic = (blackProbability ?? 0) >= QualityThresholds.semanticMaybe
            || (plainProbability ?? 0) >= QualityThresholds.semanticMaybe
        return dark || blurry || semantic
    }
}

public struct VideoSignals: Sendable, Hashable, Codable {
    /// Bump when the extraction changes so cached values are recomputed.
    public static let revision = 3

    public var duration: TimeInterval
    public var posterDHash: UInt64
    public var posterPrint: FeaturePrint
    /// Empty when the video was not frame-sampled.
    public var frames: [VideoFrameSignals]
    /// Quality of the poster frame; nil for blobs cached before it existed.
    public var posterQuality: QualitySignals?
    /// A frame sample was requested but timed out or was unreadable; `frames` is then empty. VideoPipeline caches
    /// an unreadable one as poster-only (`sampleUnreadable`), and never caches a timed-out one (retried next run).
    public var sampleIncomplete: Bool
    /// The low-quality copy was fetched but has no readable video (no track, zero duration). Unlike a timeout,
    /// retrying cannot help, so such signals are cached as poster-only.
    public var sampleUnreadable: Bool

    public init(duration: TimeInterval, posterDHash: UInt64, posterPrint: FeaturePrint, frames: [VideoFrameSignals],
                sampleIncomplete: Bool = false, sampleUnreadable: Bool = false, posterQuality: QualitySignals? = nil) {
        self.posterQuality = posterQuality
        self.sampleUnreadable = sampleUnreadable
        self.sampleIncomplete = sampleIncomplete
        self.duration = duration; self.posterDHash = posterDHash
        self.posterPrint = posterPrint; self.frames = frames
    }

    private enum CodingKeys: String, CodingKey {
        case duration, posterDHash, posterPrint, frames, posterQuality, sampleIncomplete, sampleUnreadable
    }

    /// Blobs cached before `sampleUnreadable` existed decode with it false.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        posterDHash = try c.decode(UInt64.self, forKey: .posterDHash)
        posterPrint = try c.decode(FeaturePrint.self, forKey: .posterPrint)
        frames = try c.decode([VideoFrameSignals].self, forKey: .frames)
        posterQuality = try c.decodeIfPresent(QualitySignals.self, forKey: .posterQuality)
        sampleIncomplete = try c.decode(Bool.self, forKey: .sampleIncomplete)
        sampleUnreadable = try c.decodeIfPresent(Bool.self, forKey: .sampleUnreadable) ?? false
    }

    public var sampled: Bool { !frames.isEmpty }

    /// Fraction of sampled frames that are dark, very blurry, black or plain; 0 when unsampled.
    public var badFrameRatio: Double {
        guard sampled else { return 0 }
        return Double(frames.filter(\.isBad).count) / Double(frames.count)
    }

    /// Mean feature-print distance between consecutive sampled frames; 0 with fewer than two.
    public var change: Double {
        guard frames.count >= 2 else { return 0 }
        var total: Float = 0
        for i in 1..<frames.count { total += frames[i - 1].print.distance(to: frames[i].print) }
        return Double(total / Float(frames.count - 1))
    }

    /// Sharpness used to rank takes: the median of sampled frames, else the poster's.
    public var keeperSharpness: Double { sampled ? medianSharpness : (posterQuality?.sharpness ?? 0) }

    public var anyFaces: Bool { frames.contains { $0.quality.faceCount > 0 } }

    /// Frames with at least one face and no closed-eyed face.
    public var goodFaceFrames: Int {
        frames.filter { $0.quality.faceCount > 0 && $0.quality.eyesClosedCount == 0 }.count
    }

    public var medianSharpness: Double {
        let s = frames.map(\.quality.sharpness).sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Symmetric (max of both directions) mean best-match feature-print distance between the two frame sequences;
    /// nil if either video is unsampled.
    public func sequenceDistance(to other: VideoSignals) -> Float? {
        guard sampled, other.sampled else { return nil }
        func directed(_ a: [VideoFrameSignals], _ b: [VideoFrameSignals]) -> Float {
            a.reduce(Float(0)) { sum, f in sum + (b.map { f.print.distance(to: $0.print) }.min() ?? 0) } / Float(a.count)
        }
        return max(directed(frames, other.frames), directed(other.frames, frames))
    }
}

extension AnalysisCache {
    /// Returns nil on a miss, a changed modification date, a different `VideoSignals.revision`, or a corrupt blob.
    public func fetchVideoAsync(assetID: String, modificationDate: Date?) async throws -> VideoSignals? {
        guard let blob = try await fetchVideoBlobAsync(assetID: assetID, modificationDate: modificationDate,
                                                        revision: VideoSignals.revision) else { return nil }
        return try? JSONDecoder().decode(VideoSignals.self, from: blob)
    }

    public func upsertVideoAsync(assetID: String, modificationDate: Date?, _ signals: VideoSignals) async throws {
        let blob = try JSONEncoder().encode(signals)
        try await upsertVideoBlobAsync(assetID: assetID, modificationDate: modificationDate,
                                       revision: VideoSignals.revision, blob)
    }
}
