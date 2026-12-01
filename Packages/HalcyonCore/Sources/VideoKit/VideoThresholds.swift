import Foundation

public enum VideoThresholds {
    public static let accidentalMaxDuration: TimeInterval = 5
    public static let accidentalBadFrameRatio = 0.6
    public static let takesWindow: TimeInterval = 900
    public static let takeMatchDistance: Float = 0.42
    public static let longMinDuration: TimeInterval = 30
    public static let boringChange = 0.22
    public static let boringBadFrameRatio = 0.6
    /// A video that is a candidate only through a time neighbour is sampled only if a neighbour's poster is this close.
    public static let takePosterGate: Float = 0.5
    /// Poster dHash Hamming distance that also passes the take gate.
    public static let takePosterHashGate = 12
    /// Unsampled videos whose posters are this close (and within `takesWindow`) are "likely takes".
    public static let likelyTakePosterDistance: Float = 0.3
    public static let duplicateDurationTolerance: TimeInterval = 0.05
    public static let duplicateDateTolerance: TimeInterval = 1
    public static let duplicatePrintDistance: Float = 0.05
    public static let framesLong = 4
    public static let framesShort = 4
    public static let timeout: TimeInterval = 15
    public static let maxConcurrentSampling = 3
}
