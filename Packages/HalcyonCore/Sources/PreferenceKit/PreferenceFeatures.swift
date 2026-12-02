import Foundation
import AnalysisKit
import LibraryKit

/// Builds the raw (unstandardised) feature vector the preference models learn from.
///
/// Layout (version 1, 526 values):
/// - 0..<512: the L2-normalised image embedding;
/// - 512: log10(sharpness + 1e-6), 513: meanLuma, 514: darkFraction, 515: brightFraction,
///   516: aesthetics ?? 0, 517: aestheticsMissing, 518: isUtility (nil = 0), 519: min(faceCount, 5),
///   520: eyesClosedCount, 521: faceQuality ?? 0, 522: qualityMissing (when 1, slots 512...521 are 0);
/// - 523: isScreenshot, 524: hasAdjustments, 525: log2(megapixels + 0.01).
public enum PreferenceFeatures {
    /// Feature version of snapshots made with the bundled MobileCLIP embedder. Bump whenever the layout or any
    /// value's definition changes; older snapshots are then ignored.
    public static let mobileCLIPVersion = 1
    public static let mobileCLIPID = "mobileclip-s2-image@3e0a7bf"

    /// The feature version for snapshots made with `embedderID`, so learning never mixes two models' vectors.
    /// MobileCLIP (and nil, for callers without an embedder) is `mobileCLIPVersion`; any other model gets a
    /// stable value of at least 1000 derived from its identifier (FNV-1a, 32-bit).
    public static func version(forEmbedder embedderID: String?) -> Int {
        guard let embedderID, embedderID != mobileCLIPID else { return mobileCLIPVersion }
        var hash: UInt32 = 2_166_136_261
        for byte in embedderID.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return 1000 + Int(hash % 1_000_000_000)
    }
    public static let embeddingDimension = 512
    public static let dimension = 526

    /// `embedding` is normalised to unit length here; a wrong-sized embedding is truncated or zero-padded
    /// to 512 values (callers should only pass embeddings from the 512-dimension embedder).
    public static func vector(embedding: [Float], quality: QualitySignals?, asset: AssetInfo) -> [Float] {
        var out = [Float](repeating: 0, count: dimension)
        let normalised = EmbeddingMath.normalized(embedding)
        for i in 0..<min(normalised.count, embeddingDimension) { out[i] = normalised[i] }

        let base = embeddingDimension
        if let q = quality {
            out[base + 0] = Float(log10(q.sharpness + 1e-6))
            out[base + 1] = Float(q.meanLuma)
            out[base + 2] = Float(q.darkFraction)
            out[base + 3] = Float(q.brightFraction)
            out[base + 4] = Float(q.aesthetics ?? 0)
            out[base + 5] = q.aesthetics == nil ? 1 : 0
            out[base + 6] = q.isUtility == true ? 1 : 0
            out[base + 7] = Float(min(q.faceCount, 5))
            out[base + 8] = Float(q.eyesClosedCount)
            out[base + 9] = Float(q.faceQuality ?? 0)
            out[base + 10] = 0
        } else {
            out[base + 10] = 1
        }
        out[base + 11] = asset.isScreenshot ? 1 : 0
        out[base + 12] = asset.hasAdjustments ? 1 : 0
        let megapixels = Double(asset.pixelWidth) * Double(asset.pixelHeight) / 1_000_000
        out[base + 13] = Float(log2(megapixels + 0.01))
        return out
    }

    /// True when a stored snapshot can be used with models of feature version `expected`.
    static func isUsable(version: Int, values: [Float], expected: Int) -> Bool {
        version == expected && values.count == dimension
    }
}
