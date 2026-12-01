import AnalysisKit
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
    /// "Blurry" starts ticked when Apple's quality score is also at most this (and no faces).
    public static let blurryTickAesthetics = -0.6
    /// "Low quality" starts ticked at or below this score (and no faces).
    public static let lowQualityTickAesthetics = -0.6
    // Semantic
    public static let semanticMaybe = 0.50
    public static let blackProbability = 0.80
    public static let blackMeanLuma = 0.15
    /// The semantic black route also needs almost no bright pixels (no fireworks / stage lights) and no faces.
    public static let blackMaxBrightFraction = 0.02
    public static let screenTick = 0.70
    public static let plainSurfaceTick = 0.70
    public static let plainSurfaceTickAesthetics = 0.3
    public static let savedImageTick = 0.70
    public static let foodMaxAesthetics = 0.3
    /// Food starts ticked below this score (and no faces).
    public static let foodTickAesthetics = 0.0
    public static let sceneryMaxAesthetics = 0.0
    /// Scenery starts ticked at or below this score (and no faces).
    public static let sceneryTickAesthetics = -0.3
    // Keeper margins (differences smaller than these never flip a keeper)
    public static let faceQualityMargin = 0.1
    public static let sharpnessRatio = 1.3
    public static let exposureMargin = 0.15
    public static let aestheticsMargin = 0.15
    public static let downscaleAreaRatio = 1.5

    /// The photo "dark" rule, shared by Clean Up and video frames.
    public static func isDark(_ q: QualitySignals) -> Bool {
        q.meanLuma < darkMeanLuma && q.darkFraction >= darkFraction && q.brightFraction < darkMaxBrightFraction
    }
}
