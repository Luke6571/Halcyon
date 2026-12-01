import Foundation

public enum SemanticCategory: String, Sendable, Hashable, CaseIterable, Codable {
    case screen, receipt, document, note, ticketSign, savedImage, food, plainSurface, scenery
    /// Used only by the dark rule.
    case black
    /// The competing "ordinary photo" class; never yields a match.
    case normal
}

/// Text-prompt vectors precomputed at build time (Resources/semantic-prompts.json).
public struct SemanticPrompts: Sendable, Decodable {
    public struct Entry: Sendable, Decodable {
        public let category: String
        public let text: String
        public let vector: [Float]
        public init(category: String, text: String, vector: [Float]) {
            self.category = category; self.text = text; self.vector = vector
        }
    }
    public let embedderID: String
    public let promptVersion: Int
    public let temperature: Float
    public let prompts: [Entry]

    public init(embedderID: String, promptVersion: Int, temperature: Float, prompts: [Entry]) {
        self.embedderID = embedderID; self.promptVersion = promptVersion
        self.temperature = temperature; self.prompts = prompts
    }

    /// nil on any error.
    public static func load(from url: URL) -> SemanticPrompts? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SemanticPrompts.self, from: data)
    }
}

public struct SemanticMatch: Sendable, Hashable {
    /// nil when no suggestion category reaches 0.50.
    public let category: SemanticCategory?
    public let probability: Double
    public let blackProbability: Double
    /// Probability of `.plainSurface` regardless of whether it is the top category.
    public let plainProbability: Double

    public init(category: SemanticCategory?, probability: Double, blackProbability: Double, plainProbability: Double = 0) {
        self.category = category; self.probability = probability
        self.blackProbability = blackProbability; self.plainProbability = plainProbability
    }
}

public struct SemanticClassifier: Sendable {
    public static let embeddingCount = 512
    private let vectors: [[Float]]
    private let categories: [SemanticCategory]
    private let temperature: Float

    /// nil when the embedder IDs differ or `embedderID` is nil.
    public init?(prompts: SemanticPrompts, embedderID: String?) {
        guard let embedderID, embedderID == prompts.embedderID else { return nil }
        var vectors: [[Float]] = [], categories: [SemanticCategory] = []
        for e in prompts.prompts {
            guard let c = SemanticCategory(rawValue: e.category), e.vector.count == Self.embeddingCount else { continue }
            vectors.append(e.vector); categories.append(c)
        }
        guard !vectors.isEmpty else { return nil }
        self.vectors = vectors; self.categories = categories; self.temperature = prompts.temperature
    }

    /// `embedding` must be L2-normalised (like the prompt vectors), so the dot product is a cosine similarity;
    /// an unnormalised vector skews the softmax. nil if the embedding isn't 512 long.
    public func classify(_ embedding: [Float]) -> SemanticMatch? {
        guard embedding.count == Self.embeddingCount else { return nil }
        let logits: [Float] = vectors.map { v in
            var dot: Float = 0
            for i in 0..<Self.embeddingCount { dot += v[i] * embedding[i] }
            return dot * temperature
        }
        let maxLogit = logits.max() ?? 0
        let exps = logits.map { Double(exp($0 - maxLogit)) }
        let total = exps.reduce(0, +)
        var perCategory: [SemanticCategory: Double] = [:]
        for (c, e) in zip(categories, exps) { perCategory[c, default: 0] += e / total }
        let black = perCategory[.black] ?? 0
        let plain = perCategory[.plainSurface] ?? 0
        let best = perCategory.filter { $0.key != .normal && $0.key != .black }
            .max { $0.value < $1.value }
        if let best, best.value >= QualityThresholds.semanticMaybe {
            return SemanticMatch(category: best.key, probability: best.value, blackProbability: black, plainProbability: plain)
        }
        return SemanticMatch(category: nil, probability: best?.value ?? 0, blackProbability: black, plainProbability: plain)
    }
}
