import CoreGraphics
import Foundation
import AnalysisKit
import HalcyonStore
import LibraryKit
import Recommender

public struct AnalysisProgress: Sendable, Equatable {
    public enum Phase: Sendable { case fingerprinting, checksumming, grouping }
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

    public init(suggestions: [Suggestion], unavailableCount: Int, analyzedCount: Int, keepers: [String: AssetInfo] = [:]) {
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
    private let maxConcurrency: Int
    /// Completes when the most recently started run (and every run before it) has fully finished.
    private var current: Task<Void, Never>?

    /// Blocking work (Vision, dHash, GRDB) runs on `worker`'s queue and GRDB's queue,
    /// never on the cooperative thread pool.
    public init(library: any PhotoLibrary, cache: AnalysisCache, worker: VisionWorker, maxConcurrency: Int = 4) {
        self.library = library
        self.cache = cache
        self.worker = worker
        self.maxConcurrency = max(1, maxConcurrency)
    }

    /// Runs are serialized: a run starts only after every earlier run, including cancelled ones,
    /// has fully finished. A run that is cancelled while waiting throws `CancellationError`
    /// right away; later runs still wait for the earlier ones.
    public func run(
        range: DateRange,
        allowNetworkPreviews: Bool,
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
        return try await execute(range: range, allowNetworkPreviews: allowNetworkPreviews, onProgress: onProgress)
    }

    private func execute(
        range: DateRange,
        allowNetworkPreviews: Bool,
        onProgress: @Sendable (AnalysisProgress) -> Void
    ) async throws -> AnalysisResult {
        try Task.checkCancellation()
        let assets = try await library.assets(in: range, mediaTypes: [.image])

        // 1. Fingerprint (cache first), bounded concurrency.
        let library = self.library, cache = self.cache, worker = self.worker
        var processed = 0
        let outcomes: [AnalyzedAsset?] = try await Self.boundedMap(assets, limit: maxConcurrency, work: { info in
            try await Self.fingerprint(info, library: library, cache: cache, worker: worker,
                                       allowNetwork: allowNetworkPreviews)
        }, each: {
            processed += 1
            onProgress(AnalysisProgress(processed: processed, total: assets.count, phase: .fingerprinting))
        })
        var analyzed = outcomes.compactMap { $0 }
        let unavailable = assets.count - analyzed.count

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

        // 3. Group and recommend.
        try Task.checkCancellation()
        onProgress(AnalysisProgress(processed: 0, total: 1, phase: .grouping))
        let groups = DuplicateGrouper.group(analyzed)
        let analyzedByID = Dictionary(analyzed.map { ($0.info.id, $0) }, uniquingKeysWith: { a, _ in a })
        let suggestions = Recommender.suggestions(for: groups) { keeperID, memberID in
            guard let k = analyzedByID[keeperID], let m = analyzedByID[memberID] else { return nil }
            return k.similarity(to: m)
        }
        let byID = Dictionary(groups.flatMap(\.members).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var keepers: [String: AssetInfo] = [:]
        for s in suggestions { if let k = s.keeperID { keepers[k] = byID[k] } }
        return AnalysisResult(suggestions: suggestions, unavailableCount: unavailable,
                              analyzedCount: analyzed.count, keepers: keepers)
    }

    /// nil = unavailable (skipped). Only cancellation is rethrown.
    private static func fingerprint(
        _ info: AssetInfo, library: any PhotoLibrary, cache: AnalysisCache, worker: VisionWorker,
        allowNetwork: Bool
    ) async throws -> AnalyzedAsset? {
        if let hit = try? await cache.fetchAsync(assetID: info.id, modificationDate: info.modificationDate) {
            return AnalyzedAsset(info: info, dHash: hit.dHash, featurePrint: hit.featurePrint, sha256: hit.sha256)
        }
        let image: CGImage?
        do {
            image = try await library.thumbnail(for: info.id, maxPixel: thumbnailMaxPixel,
                                                allowNetwork: allowNetwork)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        guard let image else { return nil }
        let fp: FeaturePrint, hash: UInt64
        do {
            (fp, hash, _) = try await worker.analyse(image)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        try? await cache.upsertAsync(CachedAnalysis(assetID: info.id, modificationDate: info.modificationDate,
                                         dHash: hash, featurePrint: fp, sha256: nil))
        return AnalyzedAsset(info: info, dHash: hash, featurePrint: fp)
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
