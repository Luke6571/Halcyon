import Foundation

/// Cut-offs for learned (Train mode) scores.
public enum LearningThresholds {
    /// Learned suggestion shown as Maybe at p(remove) ≥ this.
    public static let maybe = 0.75
    /// Learned suggestion ticked (or Maybe clutter promoted) at p(remove) ≥ this, when qualified and not in an album.
    public static let tick = 0.90
    /// Ticked clutter demoted to Maybe at p(remove) ≤ this, when qualified.
    public static let demote = 0.20
    /// The pair model decides a keeper when P(better) ≥ this for either side.
    public static let pairConfident = 0.75
}
