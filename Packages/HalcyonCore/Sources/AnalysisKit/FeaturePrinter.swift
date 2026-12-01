import CoreGraphics
import Foundation
import Vision

/// Tuning constants shared by the duplicate-detection pipeline.
public enum Thresholds {
    /// Maximum feature-print distance at which two images count as near-duplicates.
    /// Measured (Revision2, synthetic fixtures): JPEG q0.5 round-trip 0.154; unrelated noise 0.454; checkerboard vs gradient 0.789.
    public static let nearDuplicateDistance: Float = 0.35
    /// Maximum dHash Hamming distance for a pair to be sent on to feature-print confirmation.
    public static let dHashPrefilter = 12
    /// A near-duplicate member starts ticked only when its direct feature-print distance to the
    /// keeper is at most this value (and its dHash Hamming distance at most `autoTickHamming`).
    public static let autoTickDistance: Float = 0.25
    /// Maximum dHash Hamming distance to the keeper for a near-duplicate member to start ticked.
    public static let autoTickHamming = 8
}

/// Direct similarity between two analysed images.
public struct NearSimilarity: Sendable, Hashable {
    /// Feature-print distance.
    public let distance: Float
    /// dHash Hamming distance.
    public let hamming: Int

    public init(distance: Float, hamming: Int) {
        self.distance = distance
        self.hamming = hamming
    }
}

/// A Vision feature print stored as raw Float32 elements, so it can be persisted
/// (e.g. as a SQLite blob) and compared later without the original observation.
public struct FeaturePrint: Sendable, Hashable, Codable {
    public let data: Data
    public let elementCount: Int

    public init(data: Data, elementCount: Int) {
        self.data = data
        self.elementCount = elementCount
    }

    /// Euclidean distance over the Float32 elements; matches `VNFeaturePrintObservation.computeDistance`.
    /// Precondition: both prints have the same `elementCount` (mixing Vision revisions is a programmer error).
    public func distance(to other: FeaturePrint) -> Float {
        precondition(elementCount == other.elementCount, "FeaturePrint element counts differ")
        precondition(data.count == elementCount * MemoryLayout<Float>.size
                     && other.data.count == data.count, "FeaturePrint data size mismatch")
        return data.withUnsafeBytes { (a: UnsafeRawBufferPointer) -> Float in
            other.data.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Float in
                var sum: Float = 0
                for i in 0..<elementCount {
                    let d = a.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                        - b.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                    sum += d * d
                }
                return sum.squareRoot()
            }
        }
    }
}

public struct FeaturePrinter: Sendable {
    /// Pinned Vision request revision. Stored prints are only comparable within one revision,
    /// so caches should be invalidated when this changes.
    public static let revision = VNGenerateImageFeaturePrintRequestRevision2

    public init() {}

    public func featurePrint(for image: CGImage) throws -> FeaturePrint {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = Self.revision
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let observation = request.results?.first,
              observation.elementType == .float else {
            throw FeaturePrinterError.noResult
        }
        return FeaturePrint(data: observation.data, elementCount: observation.elementCount)
    }
}

public enum FeaturePrinterError: Error, Sendable {
    case noResult
}
