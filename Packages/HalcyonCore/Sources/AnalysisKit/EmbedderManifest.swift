import Foundation

/// Describes a user-installed Core ML image model: `<Models>/<folder>/manifest.json` next to the compiled model.
public struct EmbedderManifest: Codable, Sendable, Equatable {
    /// Stable id stored with embeddings and label snapshots, e.g. "my-model@2".
    public let identifier: String
    public let displayName: String
    /// The compiled model's folder name inside the same folder, e.g. "Model.mlmodelc".
    public let model: String
    /// Name of the image input.
    public let input: String
    /// Name of the embedding output (a multi-array of `dimension` values).
    public let output: String
    public let dimension: Int

    public init(identifier: String, displayName: String, model: String, input: String, output: String, dimension: Int) {
        self.identifier = identifier
        self.displayName = displayName
        self.model = model
        self.input = input
        self.output = output
        self.dimension = dimension
    }
}

/// One image model Halcyon can use. `manifest` is nil for the bundled MobileCLIP model.
public struct ModelEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let modelURL: URL
    public let manifest: EmbedderManifest?

    public init(id: String, displayName: String, modelURL: URL, manifest: EmbedderManifest?) {
        self.id = id
        self.displayName = displayName
        self.modelURL = modelURL
        self.manifest = manifest
    }
}
