import SwiftUI
import os
import AnalysisKit
import CleanUpFeature
import HalcyonStore
import LibraryKit

@main
struct HalcyonApp: App {
    private let library: any PhotoLibrary
    @State private var model: CleanUpModel

    init() {
        let library = PhotoKitLibrary()
        let cache = Self.openCache()
        let pipeline = AnalysisPipeline(library: library, cache: cache, printer: FeaturePrinter())
        self.library = library
        _model = State(initialValue: CleanUpModel(library: library, pipeline: pipeline, cache: cache))
    }

    var body: some Scene {
        WindowGroup {
            RootView(library: library, cleanUp: model)
        }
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
