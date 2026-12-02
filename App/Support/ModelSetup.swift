import AnalysisKit
import Foundation
import os

/// Picks the image model at launch: the bundled MobileCLIP, or a model the user installed in the Models folder
/// and chose in Settings. Changing the choice applies after relaunch.
@MainActor
enum ModelSetup {
    static let selectionKey = "imageModelID"
    private static let log = Logger(subsystem: "com.halcyon.app", category: "embedder")

    /// The model loaded at launch (nil when none could be loaded).
    private(set) static var activeID: String?
    /// Set when the chosen installed model turned out to be broken (shown in Settings).
    private(set) static var problem: String?

    /// `~/Library/Containers/…/Application Support/Halcyon/Models` (inside the sandbox).
    static var modelsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Halcyon/Models", isDirectory: true)
    }

    private static var bundledEntry: ModelEntry? {
        Bundle.main.url(forResource: "MobileCLIP-S2-Image", withExtension: "mlmodelc").map {
            ModelEntry(id: MobileCLIPEmbedder.bundledIdentifier, displayName: "MobileCLIP-S2 (built in)",
                       modelURL: $0, manifest: nil)
        }
    }

    /// Every usable model; problems with installed folders are logged.
    static func catalog() -> [ModelEntry] {
        let (entries, problems) = ModelCatalog.discover(userFolder: modelsFolder, bundled: bundledEntry)
        for p in problems { log.error("Skipped model folder \(p, privacy: .public)") }
        return entries
    }

    /// Loads the chosen model, falling back to the bundled one if it can't be loaded.
    static func loadEmbedder() -> (any ImageEmbedder)? {
        try? FileManager.default.createDirectory(at: modelsFolder, withIntermediateDirectories: true)
        let entries = catalog()
        let chosen = ModelCatalog.select(UserDefaults.standard.string(forKey: selectionKey), in: entries)
        var embedder = chosen.flatMap(make)
        if embedder == nil, let bundled = bundledEntry, chosen?.id != bundled.id {
            log.error("Falling back to the built-in model")
            embedder = make(bundled)
        }
        if embedder == nil { log.error("No image model could be loaded; Train is disabled") }
        activeID = embedder?.identifier
        if let custom = embedder as? CoreMLImageEmbedder, let entry = chosen { probe(custom, name: entry.displayName) }
        return embedder
    }

    /// Loads an installed model off the main thread to check it matches its manifest. If it doesn't, the saved
    /// choice is cleared so the next launch uses the built-in model, and Settings explains why.
    private static func probe(_ embedder: CoreMLImageEmbedder, name: String) {
        Task.detached(priority: .utility) {
            do {
                try embedder.validate()
            } catch {
                let message = "\(name) couldn't be loaded (\(error.localizedDescription)). Quit and reopen Halcyon to go back to the built-in model."
                await MainActor.run {
                    problem = message
                    UserDefaults.standard.removeObject(forKey: selectionKey)
                    log.error("\(message, privacy: .public)")
                }
            }
        }
    }

    private static func make(_ entry: ModelEntry) -> (any ImageEmbedder)? {
        do {
            if let manifest = entry.manifest {
                return try CoreMLImageEmbedder(manifest: manifest, modelURL: entry.modelURL)
            }
            return try MobileCLIPEmbedder(compiledModelURL: entry.modelURL)
        } catch {
            log.error("Loading \(entry.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
