import CoreGraphics
import CoreML
import Foundation
import Vision

public enum EmbedderError: Error, Equatable {
    case missingInput
    case missingOutput
    case unexpectedShape(Int)
    case modelNotFound
}

/// Apple MobileCLIP-S2 image encoder (Core ML). Output is L2-normalised, 512 values.
public final class MobileCLIPEmbedder: ImageEmbedder, @unchecked Sendable {
    public static let bundledIdentifier = "mobileclip-s2-image@3e0a7bf"
    public let identifier = MobileCLIPEmbedder.bundledIdentifier
    public let dimension = 512

    private let compiledModelURL: URL
    private let lock = NSLock()
    /// Loaded on first `embed` (under `lock`), which runs on VisionWorker's queue: loading takes seconds.
    private var loaded: (model: MLModel, constraint: MLImageConstraint)?

    /// Only checks that the compiled model exists; the model itself loads on the first `embed`.
    public init(compiledModelURL: URL) throws {
        guard FileManager.default.fileExists(atPath: compiledModelURL.path) else {
            throw EmbedderError.modelNotFound
        }
        self.compiledModelURL = compiledModelURL
    }

    // Caller holds `lock`.
    private func loadedModel() throws -> (model: MLModel, constraint: MLImageConstraint) {
        if let loaded { return loaded }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        let model = try MLModel(contentsOf: compiledModelURL, configuration: configuration)
        guard let constraint = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else {
            throw EmbedderError.missingInput
        }
        loaded = (model, constraint)
        return (model, constraint)
    }

    /// Compiles an `.mlpackage` into a temporary `.mlmodelc` and returns its URL.
    public static func compile(packageURL: URL) throws -> URL {
        try MLModel.compileModel(at: packageURL)
    }

    public func embed(_ image: CGImage) throws -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let (model, constraint) = try loadedModel()
        let value = try MLFeatureValue(
            cgImage: image,
            constraint: constraint,
            options: [.cropAndScale: VNImageCropAndScaleOption.centerCrop.rawValue])
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": value])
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
