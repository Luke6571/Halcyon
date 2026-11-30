import CoreGraphics
import Foundation

/// Cheap per-photo quality measurements used to choose which duplicate to keep.
public struct QualitySignals: Sendable, Hashable, Codable {
    /// Bump when the extraction changes so cached values are recomputed.
    public static let revision = 1

    /// Variance of a 3x3 Laplacian over luma (0...1) of the preview scaled to a 256 px long side.
    public var sharpness: Double
    public var meanLuma: Double
    /// Fraction of pixels with luma < 0.06.
    public var darkFraction: Double
    /// Fraction of pixels with luma > 0.97.
    public var brightFraction: Double
    /// `VNCalculateImageAestheticsScoresRequest` overall score, -1...1; nil when unavailable.
    public var aesthetics: Double?
    public var isUtility: Bool?
    public var faceCount: Int
    /// Mean `VNDetectFaceCaptureQualityRequest` quality; nil when there are no faces.
    public var faceQuality: Double?
    /// Faces whose both eyes are closed.
    public var eyesClosedCount: Int

    public init(sharpness: Double, meanLuma: Double, darkFraction: Double, brightFraction: Double,
                aesthetics: Double? = nil, isUtility: Bool? = nil, faceCount: Int = 0,
                faceQuality: Double? = nil, eyesClosedCount: Int = 0) {
        self.sharpness = sharpness
        self.meanLuma = meanLuma
        self.darkFraction = darkFraction
        self.brightFraction = brightFraction
        self.aesthetics = aesthetics
        self.isUtility = isUtility
        self.faceCount = faceCount
        self.faceQuality = faceQuality
        self.eyesClosedCount = eyesClosedCount
    }
}

public enum EyeOpenness {
    /// An eye whose height/width ratio is below this counts as closed.
    public static let closedRatio = 0.18

    /// Height/width of the bounding box of an eye's landmark points; 0 for < 3 points.
    public static func ratio(_ points: [CGPoint]) -> Double {
        guard points.count >= 3 else { return 0 }
        let xs = points.map(\.x), ys = points.map(\.y)
        let w = xs.max()! - xs.min()!, h = ys.max()! - ys.min()!
        guard w > 0 else { return 0 }
        return Double(h / w)
    }

    /// True when both eyes are closed.
    public static func isClosed(left: [CGPoint], right: [CGPoint]) -> Bool {
        ratio(left) < closedRatio && ratio(right) < closedRatio
    }
}
