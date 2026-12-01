import Foundation

public enum VideoThresholds {
    public static let accidentalMaxDuration: TimeInterval = 3
    public static let accidentalBadFrameRatio = 0.6
    public static let takesWindow: TimeInterval = 600
    public static let takeMatchDistance: Float = 0.35
    public static let longMinDuration: TimeInterval = 60
    public static let boringChange = 0.15
    public static let boringBadFrameRatio = 0.7
    public static let duplicateDurationTolerance: TimeInterval = 0.05
    public static let duplicateDateTolerance: TimeInterval = 1
    public static let duplicatePrintDistance: Float = 0.05
    public static let framesLong = 8
    public static let framesShort = 6
    public static let timeout: TimeInterval = 60
    public static let maxConcurrentSampling = 2
}
