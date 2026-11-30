import AnalysisKit
import Foundation

/// Small deterministic generator (SplitMix64); seed it for reproducible card order.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Chooses which photo or pair Train shows next.
public enum CardPicker {
    /// Without a model: uniform random. With a model: 70% of the time the candidate whose p is closest
    /// to 0.5 (the most uncertain), otherwise uniform random.
    public static func pickSingle(candidates: [(id: String, features: [Float])],
                                  pRemove: (([Float]) -> Float)?,
                                  random: inout some RandomNumberGenerator) -> String? {
        guard !candidates.isEmpty else { return nil }
        if let pRemove, Double.random(in: 0..<1, using: &random) < 0.7 {
            return candidates.min { abs(pRemove($0.features) - 0.5) < abs(pRemove($1.features) - 0.5) }?.id
        }
        return candidates.randomElement(using: &random)?.id
    }

    public static let minimumPairCosine: Float = 0.85

    public static func pairKey(_ a: String, _ b: String) -> String { a < b ? "\(a)|\(b)" : "\(b)|\(a)" }

    /// The neighbour with the highest cosine similarity (≥ 0.85) whose unordered pair key isn't excluded.
    public static func pickPair(seed: (id: String, embedding: [Float]),
                                neighbours: [(id: String, embedding: [Float])],
                                excludedKeys: Set<String>) -> String? {
        var best: (id: String, cosine: Float)?
        for n in neighbours where n.id != seed.id && !excludedKeys.contains(pairKey(seed.id, n.id)) {
            let c = EmbeddingMath.cosine(seed.embedding, n.embedding)
            guard c >= minimumPairCosine else { continue }
            if best == nil || c > best!.cosine { best = (n.id, c) }
        }
        return best?.id
    }
}
