import CoreGraphics
import CoreML
import Foundation
import Vision

/// Runs any compiled Core ML image model described by an `EmbedderManifest`: the image is centre-cropped to the
/// model's input size and the output is L2-normalised.
public final class CoreMLImageEmbedder: ImageEmbedder, @unchecked Sendable {
    public let identifier: String
    public let dimension: Int

    private let manifest: EmbedderManifest
    private let modelURL: URL
    private let lock = NSLock()
    /// Loaded on first `embed` (under `lock`), on VisionWorker's queue.
    private var loaded: (model: MLModel, constraint: MLImageConstraint)?

    /// Only checks that the compiled model exists; the model itself loads on the first `embed`.
    public init(manifest: EmbedderManifest, modelURL: URL) throws {
        guard FileManager.default.fileExists(atPath: modelURL.path) else { throw EmbedderError.modelNotFound }
        self.manifest = manifest
        self.modelURL = modelURL
        self.identifier = manifest.identifier
        self.dimension = manifest.dimension
    }

    // Caller holds `lock`.
    private func loadedModel() throws -> (model: MLModel, constraint: MLImageConstraint) {
        if let loaded { return loaded }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        let model = try MLModel(contentsOf: modelURL, configuration: configuration)
        guard let constraint = model.modelDescription.inputDescriptionsByName[manifest.input]?.imageConstraint else {
            throw EmbedderError.missingInput
        }
        loaded = (model, constraint)
        return (model, constraint)
    }

    public func embed(_ image: CGImage) throws -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let (model, constraint) = try loadedModel()
        let value = try MLFeatureValue(
            cgImage: image, constraint: constraint,
            options: [.cropAndScale: VNImageCropAndScaleOption.centerCrop.rawValue])
        let output = try model.prediction(from: try MLDictionaryFeatureProvider(dictionary: [manifest.input: value]))
        guard let array = output.featureValue(for: manifest.output)?.multiArrayValue else {
            throw EmbedderError.missingOutput
        }
        guard array.count == dimension else { throw EmbedderError.unexpectedShape(array.count) }
        var values = [Float](repeating: 0, count: dimension)
        for i in 0..<dimension { values[i] = array[i].floatValue }
        return EmbeddingMath.normalized(values)
    }
}
