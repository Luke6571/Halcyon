import PreferenceKit
import SwiftUI
import os
import AnalysisKit
import CleanUpFeature
import HalcyonStore
import LibraryKit
import Recommender
import TrainFeature
import VideoCleanUpFeature
import VideoKit

@main
struct HalcyonApp: App {
    private let library: any PhotoLibrary
    @State private var model: CleanUpModel
    @State private var videos: VideoCleanUpModel
    @State private var train: TrainModel
    @State private var section: SidebarItem? = .cleanUp

    init() {
        let library = PhotoKitLibrary()
        let cache = Self.openCache()
        let embedder = ModelSetup.loadEmbedder()
        let preferences = PreferenceService(
            cache: cache, featureVersion: PreferenceFeatures.version(forEmbedder: embedder?.identifier))
        preferences.start()
        let worker = VisionWorker(embedder: embedder)
        let semantic = Self.loadSemanticClassifier(embedderID: embedder?.identifier)
        let pipeline = AnalysisPipeline(library: library, cache: cache, worker: worker, semantic: semantic)
        let videoPipeline = VideoPipeline(library: library, cache: cache, worker: worker, semantic: semantic)
        self.library = library
        _model = State(initialValue: CleanUpModel(library: library, pipeline: pipeline, cache: cache,
                                                  preferences: preferences))
        _videos = State(initialValue: VideoCleanUpModel(library: library, pipeline: videoPipeline, cache: cache))
        _train = State(initialValue: TrainModel(library: library, cache: cache, preferences: preferences,
                                                embedderID: embedder?.identifier))
    }

    var body: some Scene {
        WindowGroup {
            RootView(library: library, cleanUp: model, videos: videos, train: train, selection: $section)
        }
        .commands {
            // ⌘Z undoes the last action in whichever section is showing.
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!canUndo)
            }
        }
    }

    private var canUndo: Bool {
        switch section ?? .cleanUp {
        case .cleanUp: model.canUndo
        case .videos: videos.canUndo
        case .train: true
        case .settings: false
        }
    }

    private func undo() {
        switch section ?? .cleanUp {
        case .cleanUp: withAnimation(.snappy) { _ = model.undo() }
        case .videos: withAnimation(.snappy) { _ = videos.undo() }
        case .train: Task { await train.undo() }
        case .settings: break
        }
    }

    private static func loadSemanticClassifier(embedderID: String?) -> SemanticClassifier? {
        let log = Logger(subsystem: "com.halcyon.app", category: "semantic")
        guard let url = Bundle.main.url(forResource: "semantic-prompts", withExtension: "json"),
              let prompts = SemanticPrompts.load(from: url) else {
            log.error("semantic-prompts.json missing or unreadable; semantic categories are disabled")
            return nil
        }
        guard let embedderID else {
            log.error("Image embedder is missing; semantic categories are disabled")
            return nil
        }
        guard let classifier = SemanticClassifier(prompts: prompts, embedderID: embedderID) else {
            log.error("Semantic prompts (embedder \(prompts.embedderID)) do not match the loaded embedder \(embedderID); semantic categories are disabled")
            return nil
        }
        return classifier
    }

    private static func openCache() -> AnalysisCache {
        let log = Logger(subsystem: "com.halcyon.app", category: "cache")
        do {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Halcyon", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return try AnalysisCache(path: dir.appendingPathComponent("halcyon.sqlite").path)
        } catch {
            log.error("Opening cache failed, using in-memory: \(error.localizedDescription)")
            // An in-memory database cannot realistically fail to open.
            return try! AnalysisCache(path: ":memory:")
        }
    }
}
