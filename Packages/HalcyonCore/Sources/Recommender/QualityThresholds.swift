import Foundation

/// Tunable cut-offs for clutter classification and keeper selection.
public enum QualityThresholds {
    // Clutter
    public static let darkMeanLuma = 0.06
    public static let darkFraction = 0.9
    /// Dark requires almost no bright pixels, so fireworks / stage lights on black are not ticked.
    public static let darkMaxBrightFraction = 0.002
    public static let veryBlurrySharpness = 0.0002
    public static let blurrySharpness = 0.0015
    public static let accidentalAesthetics = -0.5
    public static let accidentalMeanLuma = 0.08
    public static let lowQualityAesthetics = -0.3
    // Keeper margins (differences smaller than these never flip a keeper)
    public static let faceQualityMargin = 0.1
    public static let sharpnessRatio = 1.3
    public static let exposureMargin = 0.15
    public static let aestheticsMargin = 0.15
    public static let downscaleAreaRatio = 1.5
}
