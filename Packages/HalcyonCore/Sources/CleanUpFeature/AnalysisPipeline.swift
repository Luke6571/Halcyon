import CoreGraphics
import Foundation
import AnalysisKit
import HalcyonStore
import LibraryKit
import PreferenceKit
import Recommender

public struct AnalysisProgress: Sendable, Equatable {
    public enum Phase: Sendable { case readingLibrary, fingerprinting, checksumming, grouping }
    public let processed: Int
    public let total: Int
    public let phase: Phase

    public init(processed: Int, total: Int, phase: Phase) {
        self.processed = processed
        self.total = total
        self.phase = phase
    }
}

public struct AnalysisResult: Sendable {
    public let suggestions: [Suggestion]
    public let unavailableCount: Int
    public let analyzedCount: Int
    /// keeperID -> AssetInfo, for every keeper referenced by `suggestions`.
    public let keepers: [String: AssetInfo]
    /// assetID -> quality signals, for every analysed asset whose signals are known.
    public let quality: [String: QualitySignals]
    /// assetID -> image embedding, for every analysed asset that has one.
    public let embeddings: [String: [Float]]
    /// assetID -> full preference feature vector, for every asset with an embedding.
    public let features: [String: [Float]]
    /// assetID -> semantic match, for every analysed asset with an embedding (when a classifier is set).
    public let semantic: [String: SemanticMatch]
    /// Categories the user habitually removes (empty without a classifier).
    public let habits: Set<SemanticCategory>
    /// Generation of the preference snapshot used for this run, if any.
    public let preferenceGeneration: Int?
    /// Every asset that was analysed, suggested or not (used by diagnostics export).
    public let analyzedAssets: [AssetInfo]
    /// How long each phase took: reading, fingerprinting, checksumming, grouping.
    public var timings: [PhaseTiming] = []

    public init(suggestions: [Suggestion], unavailableCount: Int, analyzedCount: Int,
                keepers: [String: AssetInfo] = [:], quality: [String: QualitySignals] = [:],
                embeddings: [String: [Float]] = [:], features: [String: [Float]] = [:],
                semantic: [String: SemanticMatch] = [:], habits: Set<SemanticCategory> = [],
                preferenceGeneration: Int? = nil, analyzedAssets: [AssetInfo] = []) {
        self.analyzedAssets = analyzedAssets
        self.embeddings = embeddings
        self.features = features
        self.semantic = semantic
        self.habits = habits
        self.preferenceGeneration = preferenceGeneration
        self.quality = quality
        self.keepers = keepers
        self.suggestions = suggestions
        self.unavailableCount = unavailableCount
        self.analyzedCount = analyzedCount
    }
}

public actor AnalysisPipeline {
    private static let thumbnailMaxPixel = 512

    private let library: any PhotoLibrary
    private let cache: AnalysisCache
    private let worker: VisionWorker
    private let semantic: SemanticClassifier?
    private let maxConcurrency: Int
    /// Feature version of label snapshots made with this pipeline's image model.
    public nonisolated let featureVersion: Int
    /// Completes when the most recently started run (and every run before it) has fully finished.
    private var current: Task<Void, Never>?

    /// Blocking work (Vision, dHash, GRDB) runs on `worker`'s queue and GRDB's queue,
    /// never on the cooperative thread pool.
    public init(library: any PhotoLibrary, cache: AnalysisCache, worker: VisionWorker,
                semantic: SemanticClassifier? = nil, maxConcurrency: Int = 4) {
        self.library = library
        self.cache = cache
        self.worker = worker
        self.semantic = semantic
        self.maxConcurrency = max(1, maxConcurrency)
        self.featureVersion = PreferenceFeatures.version(forEmbedder: worker.embedderID)
    }

    /// Runs are serialized: a run starts only after every earlier run, including cancelled ones,
    /// has fully finished. A run that is cancelled while waiting throws `CancellationError`
    /// right away; later runs still wait for the earlier ones.
    public func run(
        range: DateRange,
        allowNetworkPreviews: Bool,
        preference: PreferenceSnapshot? = nil,
        onProgress: @Sendable (AnalysisProgress) -> Void
    ) async throws -> AnalysisResult {
        let previous = current
        let (finished, finish) = AsyncStream<Never>.makeStream()
        current = Task {
            await previous?.value
            for await _ in finished {}
        }
        defer { finish.finish() }
        if let previous { try await Self.wait(for: previous) }
        return try await execute(range: range, allowNetworkPreviews: allowNetworkPreviews, preference: preference,
                                 onProgress: onProgress)
    }

    private func execute(
        range: DateRange,
        allowNetworkPreviews: Bool,
        preference: PreferenceSnapshot?,
        onProgress: @Sendable (AnalysisProgress) -> Void
    ) async throws -> AnalysisResult {
        try Task.checkCancellation()
        var phaseClock = PhaseClock()
        onProgress(AnalysisProgress(processed: 0, total: 0, phase: .readingLibrary))
        let assets = try await library.assets(in: range, mediaTypes: [.image])
        phaseClock.lap("reading")

        // 1. Fingerprint (cache first), bounded concurrency.
        let library = self.library, cache = self.cache, worker = self.worker
        var processed = 0
        let outcomes: [Fingerprint?] = try await Self.boundedMap(assets, limit: maxConcurrency, work: { info in
            try await Self.fingerprint(info, library: library, cache: cache, worker: worker,
                                       allowNetwork: allowNetworkPreviews)
        }, each: {
            processed += 1
            onProgress(AnalysisProgress(processed: processed, total: assets.count, phase: .fingerprinting))
        })
        var analyzed = outcomes.compactMap { $0?.asset }
        var qualityByID: [String: QualitySignals] = [:]
        var embeddingByID: [String: [Float]] = [:]
        for o in outcomes {
            guard let o else { continue }
            if let q = o.quality { qualityByID[o.asset.info.id] = q }
            if let e = o.embedding { embeddingByID[o.asset.info.id] = e }
        }
        var featuresByID: [String: [Float]] = [:]
        for a in analyzed {
            guard let e = embeddingByID[a.info.id] else { continue }
            featuresByID[a.info.id] = PreferenceFeatures.vector(embedding: e, quality: qualityByID[a.info.id], asset: a.info)
        }
        let unavailable = assets.count - analyzed.count
        phaseClock.lap("fingerprinting")

        // 2. Checksum exact-duplicate candidates only.
        var indexByID: [String: Int] = [:]
        for (i, a) in analyzed.enumerated() { indexByID[a.info.id] = i }
        let needChecksum = DuplicateGrouper.exactCandidates(analyzed).flatMap { $0 }.filter { $0.sha256 == nil }
        var checked = 0
        let hashes: [Data?] = try await Self.boundedMap(needChecksum, limit: maxConcurrency, work: { asset in
            try await Self.checksum(asset.info.id, library: library, cache: cache)
        }, each: {
            checked += 1
            onProgress(AnalysisProgress(processed: checked, total: needChecksum.count, phase: .checksumming))
        })
        for (asset, sha) in zip(needChecksum, hashes) {
            if let i = indexByID[asset.info.id] { analyzed[i].sha256 = sha }
        }
        if needChecksum.isEmpty {
            onProgress(AnalysisProgress(processed: 0, total: 0, phase: .checksumming))
        }

        phaseClock.lap("checksumming")

        // 3. Group and recommend.
        try Task.checkCancellation()
        onProgress(AnalysisProgress(processed: 0, total: 1, phase: .grouping))
        let groups = DuplicateGrouper.group(analyzed)
        let analyzedByID = Dictionary(analyzed.map { ($0.info.id, $0) }, uniquingKeysWith: { a, _ in a })
        let duplicateSuggestions = Recommender.suggestions(
            for: groups, quality: { qualityByID[$0] },
            similarity: { keeperID, memberID in
                guard let k = analyzedByID[keeperID], let m = analyzedByID[memberID] else { return nil }
                return k.similarity(to: m)
            },
            pairPreference: { a, b in
                guard let preference, let fa = featuresByID[a], let fb = featuresByID[b] else { return nil }
                return preference.pBetter(fa, fb).map(Double.init)
            })
        // Every member of every group (keepers included) is excluded: duplicates win over clutter.
        let grouped = Set(groups.flatMap(\.members).map(\.id))
        var semanticByID: [String: SemanticMatch] = [:]
        if let semantic {
            for (id, e) in embeddingByID { if let m = semantic.classify(e) { semanticByID[id] = m } }
        }
        let clutter = ClutterClassifier.suggestions(for: analyzed.map(\.info), quality: { qualityByID[$0] },
                                                    semantic: { semanticByID[$0] }, excluding: grouped)
        var habits: Set<SemanticCategory> = []
        if let semantic {
            let singles: [SingleSample]
            do {
                singles = try await cache.trainingSinglesAsync()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                singles = []
            }
            habits = HabitRule.habits(singles.compactMap { sample in
                guard sample.features.version == featureVersion,
                      sample.features.values.count >= SemanticClassifier.embeddingCount else { return nil }
                let m = semantic.classify(Array(sample.features.values.prefix(SemanticClassifier.embeddingCount)))
                return (category: m?.category, isRemove: sample.isRemove)
            })
        }
        // Fail safe: if the protected keeps can't be determined, the habit rule is skipped entirely.
        var protectedKeeps: Set<String>?
        if !habits.isEmpty {
            protectedKeeps = try await Self.protectedKeeps(snapshot: preference?.protectedKeeps) {
                try await cache.latestLabelsAsync()
            }
            if protectedKeeps == nil { habits = [] }
        }
        // Habit first, learned adjustment second, so a learned demotion has the last word.
        let habitClutter = HabitRule.apply(clutter, categoryOf: { semanticByID[$0]?.category }, habits: habits,
                                           protected: protectedKeeps ?? [],
                                           hasFaces: { (qualityByID[$0]?.faceCount ?? 0) > 0 })
        var suggestions = duplicateSuggestions
        if let preference {
            let pRemove: (String) -> Double? = { id in
                featuresByID[id].flatMap { preference.pRemove($0) }.map(Double.init)
            }
            let adjusted = LearnedSuggester.adjust(habitClutter, pRemove: pRemove, qualified: preference.status.qualified,
                                                   protected: preference.protectedKeeps)
            let learned = LearnedSuggester.suggestions(
                for: analyzed.map(\.info), pRemove: pRemove, qualified: preference.status.qualified,
                protected: preference.protectedKeeps, excluding: grouped.union(clutter.map(\.id)))
            suggestions += adjusted + learned
        } else {
            suggestions += habitClutter
        }
        let byID = Dictionary(groups.flatMap(\.members).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var keepers: [String: AssetInfo] = [:]
        for s in duplicateSuggestions { if let k = s.keeperID { keepers[k] = byID[k] } }
        var result = AnalysisResult(suggestions: suggestions, unavailableCount: unavailable,
                              analyzedCount: analyzed.count, keepers: keepers, quality: qualityByID,
                              embeddings: embeddingByID, features: featuresByID,
                              semantic: semanticByID, habits: habits, preferenceGeneration: preference?.generation,
                              analyzedAssets: analyzed.map(\.info))
        phaseClock.lap("grouping")
        result.timings = phaseClock.timings
        return result
    }

    /// The protected keeps for the habit rule: the snapshot's when there is one, else the latest keep labels.
    /// nil when they can't be read (the caller then skips the habit rule); cancellation is rethrown.
    static func protectedKeeps(
        snapshot: Set<String>?, load: () async throws -> [String: Bool]
    ) async throws -> Set<String>? {
        if let snapshot { return snapshot }
        do {
            let latest = try await load()
            return Set(latest.compactMap { $0.value ? nil : $0.key })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private struct Fingerprint: Sendable {
        var asset: AnalyzedAsset
        var quality: QualitySignals?
        var embedding: [Float]?
    }

    /// nil = unavailable (skipped). Only cancellation is rethrown. The preview is read at most once:
    /// whatever is missing (analysis, quality, embedding) is computed from that single image.
    private static func fingerprint(
        _ info: AssetInfo, library: any PhotoLibrary, cache: AnalysisCache, worker: VisionWorker,
        allowNetwork: Bool
    ) async throws -> Fingerprint? {
        func preview() async throws -> CGImage? {
            do {
                return try await library.thumbnail(for: info.id, maxPixel: thumbnailMaxPixel,
                                                   allowNetwork: allowNetwork)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
        }
        /// nil when there is no embedder or embedding failed; embeddings are optional.
        func embed(_ image: CGImage) async throws -> [Float]? {
            guard let id = worker.embedderID else { return nil }
            let vector: [Float]?
            do {
                vector = try await worker.embed(image)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
            guard let vector else { return nil }
            try? await cache.upsertEmbeddingAsync(assetID: info.id, modificationDate: info.modificationDate,
                                                  embedderID: id, vector)
            return vector
        }
        var cachedEmbedding: [Float]?
        if let id = worker.embedderID {
            cachedEmbedding = try? await cache.fetchEmbeddingAsync(
                assetID: info.id, modificationDate: info.modificationDate, embedderID: id)
        }
        let wantsEmbedding = worker.embedderID != nil && cachedEmbedding == nil

        if let hit = try? await cache.fetchAsync(assetID: info.id, modificationDate: info.modificationDate) {
            let asset = AnalyzedAsset(info: info, dHash: hit.dHash, featurePrint: hit.featurePrint, sha256: hit.sha256)
            let cachedQuality = try? await cache.fetchQualityAsync(assetID: info.id, modificationDate: info.modificationDate)
            if cachedQuality != nil, !wantsEmbedding {
                return Fingerprint(asset: asset, quality: cachedQuality, embedding: cachedEmbedding)
            }
            // Missing quality and/or embedding: one preview read serves both. An unreadable preview
            // still counts as analysed.
            guard let image = try await preview() else {
                return Fingerprint(asset: asset, quality: cachedQuality, embedding: cachedEmbedding)
            }
            var quality = cachedQuality
            if quality == nil {
                do {
                    let q = try await worker.quality(image)
                    try? await cache.upsertQualityAsync(assetID: info.id, modificationDate: info.modificationDate, q)
                    quality = q
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    quality = nil
                }
            }
            let embedding = wantsEmbedding ? try await embed(image) : cachedEmbedding
            return Fingerprint(asset: asset, quality: quality, embedding: embedding)
        }
        guard let image = try await preview() else { return nil }
        let fp: FeaturePrint, hash: UInt64, q: QualitySignals
        do {
            (fp, hash, q) = try await worker.analyse(image)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        try? await cache.upsertAsync(CachedAnalysis(assetID: info.id, modificationDate: info.modificationDate,
                                         dHash: hash, featurePrint: fp, sha256: nil))
        try? await cache.upsertQualityAsync(assetID: info.id, modificationDate: info.modificationDate, q)
        let embedding = wantsEmbedding ? try await embed(image) : cachedEmbedding
        return Fingerprint(asset: AnalyzedAsset(info: info, dHash: hash, featurePrint: fp), quality: q,
                           embedding: embedding)
    }

    /// nil when the original cannot be read; that asset simply has no checksum.
    private static func checksum(_ id: String, library: any PhotoLibrary, cache: AnalysisCache) async throws -> Data? {
        let sha: Data
        do {
            sha = try await library.originalSHA256(for: id)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        try? await cache.setChecksumAsync(assetID: id, sha256: sha)
        return sha
    }

    /// Waits for `task` to finish, or throws `CancellationError` as soon as the caller is cancelled.
    private static func wait(for task: Task<Void, Never>) async throws {
        let gate = Gate()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                gate.install(continuation)
                Task {
                    await task.value
                    gate.open(.success(()))
                }
            }
        } onCancel: {
            gate.open(.failure(CancellationError()))
        }
    }

    /// Runs `work` over `items` with at most `limit` in flight; results keep input order.
    /// `each` is called on the caller's actor once per finished item.
    private static func boundedMap<T: Sendable, R: Sendable>(
        _ items: [T], limit: Int,
        work: @escaping @Sendable (T) async throws -> R,
        each: () -> Void,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> [R] {
        var results = [R?](repeating: nil, count: items.count)
        try await withThrowingTaskGroup(of: (Int, R).self) { group in
            var next = 0
            func addNext(_ group: inout ThrowingTaskGroup<(Int, R), any Error>) {
                let i = next
                next += 1
                let item = items[i]
                group.addTask { (i, try await work(item)) }
            }
            while next < min(limit, items.count) { addNext(&group) }
            while let (i, r) = try await group.next() {
                results[i] = r
                each()
                try Task.checkCancellation()
                if next < items.count { addNext(&group) }
            }
        }
        return results.map { $0! }
    }
}

/// A one-shot continuation: the first `open` wins, later ones are ignored.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    private var outcome: Result<Void, any Error>?
    private var opened = false

    func install(_ c: CheckedContinuation<Void, any Error>) {
        lock.lock()
        if let outcome {
            self.outcome = nil
            lock.unlock()
            c.resume(with: outcome)
            return
        }
        continuation = c
        lock.unlock()
    }

    func open(_ result: Result<Void, any Error>) {
        lock.lock()
        guard !opened else { lock.unlock(); return }
        opened = true
        if let c = continuation {
            continuation = nil
            lock.unlock()
            c.resume(with: result)
        } else {
            outcome = result
            lock.unlock()
        }
    }
}
