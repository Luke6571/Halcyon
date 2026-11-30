import CoreGraphics
import CoreML
import Foundation
import Vision

public enum EmbedderError: Error, Equatable {
    case missingInput
    case missingOutput
    case unexpectedShape(Int)
}

/// Apple MobileCLIP-S2 image encoder (Core ML). Output is L2-normalised, 512 values.
public final class MobileCLIPEmbedder: ImageEmbedder, @unchecked Sendable {
    public let identifier = "mobileclip-s2-image@3e0a7bf"
    public let dimension = 512

    private let model: MLModel
    private let constraint: MLImageConstraint
    private let lock = NSLock()

    public init(compiledModelURL: URL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        let model = try MLModel(contentsOf: compiledModelURL, configuration: configuration)
        guard let constraint = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else {
            throw EmbedderError.missingInput
        }
        self.model = model
        self.constraint = constraint
    }

    /// Compiles an `.mlpackage` into a temporary `.mlmodelc` and returns its URL.
    public static func compile(packageURL: URL) throws -> URL {
        try MLModel.compileModel(at: packageURL)
    }

    public func embed(_ image: CGImage) throws -> [Float] {
        let value = try MLFeatureValue(
            cgImage: image,
            constraint: constraint,
            options: [.cropAndScale: VNImageCropAndScaleOption.centerCrop.rawValue])
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": value])
        lock.lock()
        defer { lock.unlock() }
        let output = try model.prediction(from: input)
        guard let array = output.featureValue(for: "final_emb_1")?.multiArrayValue else {
            throw EmbedderError.missingOutput
        }
        guard array.count == dimension else { throw EmbedderError.unexpectedShape(array.count) }
        var values = [Float](repeating: 0, count: dimension)
        for i in 0..<dimension { values[i] = array[i].floatValue }
        return EmbeddingMath.normalized(values)
    }
}
