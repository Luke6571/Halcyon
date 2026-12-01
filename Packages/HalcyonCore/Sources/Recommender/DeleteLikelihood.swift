import AnalysisKit
import Foundation

/// How likely the user is to want a suggestion deleted, 0...1, for the "Most likely to delete" sort.
/// Only orders suggestions; never decides what is ticked.
public enum DeleteLikelihood {
    /// Weight of the learned P(remove) when Train has one; the rest comes from the rule.
    static let learnedWeight = 0.6

    public static func score(_ s: Suggestion, quality q: QualitySignals?, semantic: SemanticMatch?,
                             learned: Double?) -> Double {
        var r = base(s.kind, startsTicked: s.startsTicked)
        if case .clutter(let k) = s.kind {
            // A surer "what it shows" match: up to +0.2 between 50% and 100%.
            if let m = semantic, m.category?.rawValue == k.rawValue {
                r += 0.4 * (min(max(m.probability, 0.5), 1) - 0.5)
            }
            // Lower quality score -> more likely to go: ±0.15 across Apple's -1...1 range.
            if let a = q?.aesthetics { r -= 0.15 * min(max(a, -1), 1) }
        }
        if (q?.faceCount ?? 0) > 0 { r -= 0.15 }
        if s.asset.isInUserAlbum { r -= 0.1 }
        if s.reason.contains("you usually remove these") { r += 0.15 }
        r = min(max(r, 0), 1)
        guard let learned else { return r }
        return learnedWeight * min(max(learned, 0), 1) + (1 - learnedWeight) * r
    }

    private static func base(_ kind: SuggestionKind, startsTicked: Bool) -> Double {
        switch kind {
        case .exactDuplicate: return 0.97
        case .nearDuplicate: return startsTicked ? 0.85 : 0.6
        case .learned: return 0.65
        case .video: return startsTicked ? 0.8 : 0.5
        case .clutter(let k):
            switch k {
            case .dark: return 0.95
            case .accidental: return 0.92
            case .veryBlurry: return 0.88
            case .screen, .savedImage, .plainSurface: return 0.7
            case .blurry: return 0.6
            case .food: return 0.55
            case .screenshot, .utility, .lowQuality, .receipt, .ticketSign, .scenery: return 0.5
            case .document, .note: return 0.45
            }
        }
    }
}
