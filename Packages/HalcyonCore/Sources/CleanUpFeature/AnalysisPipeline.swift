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
    private let printer: FeaturePrinter
    private let maxConcurrency: Int

    public init(library: any PhotoLibrary, cache: AnalysisCache, printer: FeaturePrinter, maxConcurrency: Int = 4) {
        self.library = library
        self.cache = cache
        self.printer = printer
        self.maxConcurrency = max(1, maxConcurrency)
    }

    public func run(
        range: DateRange,
        allowNetworkPreviews: Bool,
        onProgress: @Sendable (AnalysisProgress) -> Void
    ) async throws -> AnalysisResult {
        try Task.checkCancellation()
        let assets = try await library.assets(in: range, mediaTypes: [.image])

        // 1. Fingerprint (cache first), bounded concurrency.
        let library = self.library, cache = self.cache, printer = self.printer
        var processed = 0
        let outcomes: [AnalyzedAsset?] = try await Self.boundedMap(assets, limit: maxConcurrency, work: { info in
            try await Self.fingerprint(info, library: library, cache: cache, printer: printer,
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
        for s in suggestions { keepers[s.keeperID] = byID[s.keeperID] }
        return AnalysisResult(suggestions: suggestions, unavailableCount: unavailable,
                              analyzedCount: analyzed.count, keepers: keepers)
    }

    /// nil = unavailable (skipped). Only cancellation is rethrown.
    private static func fingerprint(
        _ info: AssetInfo, library: any PhotoLibrary, cache: AnalysisCache, printer: FeaturePrinter,
        allowNetwork: Bool
    ) async throws -> AnalyzedAsset? {
        if let hit = try? cache.fetch(assetID: info.id, modificationDate: info.modificationDate) {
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
        guard let image, let fp = try? printer.featurePrint(for: image) else { return nil }
        let hash = PerceptualHash.dHash(image)
        try? cache.upsert(CachedAnalysis(assetID: info.id, modificationDate: info.modificationDate,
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
        try? cache.setChecksum(assetID: id, sha256: sha)
        return sha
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
