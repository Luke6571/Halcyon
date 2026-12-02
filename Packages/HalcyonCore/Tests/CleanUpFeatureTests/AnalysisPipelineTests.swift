import CoreGraphics
import XCTest
import AnalysisKit
@testable import CleanUpFeature
import HalcyonStore
import LibraryKit
import LibraryKitTesting
@_spi(Testing) import PreferenceKit
import Recommender
import TestSupport

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&value); lock.unlock() }
    var get: T { lock.lock(); defer { lock.unlock() }; return value }
}

/// Mean RGB of the four quadrants, repeated to 512 values and L2-normalised. Counts calls.
private final class FakeEmbedder: ImageEmbedder, @unchecked Sendable {
    let identifier = "fake-embedder@1"
    let dimension = 512
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.lock(); defer { lock.unlock() }; return count }

    func embed(_ image: CGImage) throws -> [Float] {
        lock.lock(); count += 1; lock.unlock()
        let n = 8
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        var means = [Float](repeating: 0, count: 12)
        for y in 0..<n { for x in 0..<n {
            let q = (y / (n / 2)) * 2 + (x / (n / 2))
            for c in 0..<3 { means[q * 3 + c] += Float(px[(y * n + x) * 4 + c]) / 255 / Float(n * n / 4) }
        } }
        var v = (0..<512).map { means[$0 % 12] }
        let norm = max(v.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1e-6)
        v = v.map { $0 / norm }
        return v
    }
}

/// Always returns the same vector.
private final class ConstEmbedder: ImageEmbedder, @unchecked Sendable {
    let identifier = "fake-embedder@1"
    let dimension = 512
    let vector: [Float]
    init(_ v: [Float]) { vector = v }
    func embed(_ image: CGImage) throws -> [Float] { vector }
}

final class AnalysisPipelineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private var range: DateRange { DateRange(start: t0.addingTimeInterval(-10), end: t0.addingTimeInterval(100_000)) }

    private func info(_ id: String, offset: TimeInterval = 0, w: Int = 512, h: Int = 512, size: Int64? = nil) -> AssetInfo {
        AssetInfo(id: id, creationDate: t0.addingTimeInterval(offset), modificationDate: t0, mediaType: .image,
                  pixelWidth: w, pixelHeight: h, fileSize: size, isFavorite: false, isScreenshot: false, isInUserAlbum: false, hasAdjustments: false)
    }

    private func pipeline(_ lib: FakePhotoLibrary, cache: AnalysisCache? = nil, maxConcurrency: Int = 4) throws -> AnalysisPipeline {
        AnalysisPipeline(library: lib, cache: try cache ?? AnalysisCache(path: ":memory:"),
                         worker: VisionWorker(), maxConcurrency: maxConcurrency)
    }

    /// Noise fixtures measure as soft, so they also draw clutter suggestions; these tests look at duplicates only.
    private func duplicates(_ r: AnalysisResult) -> [Suggestion] {
        r.suggestions.filter { $0.keeperID != nil }
    }

    func test_findsNearDuplicatePair_endToEnd() async throws {
        let photo = FixtureImages.noisePattern(seed: 1)
        let jpeg = FixtureImages.jpegRoundTrip(photo, quality: 0.5)
        let other = FixtureImages.checkerboard()
        let lib = FakePhotoLibrary(
            assets: [info("a", offset: 0, size: 1000), info("b", offset: 1, size: 800), info("c", offset: 2, size: 500)],
            thumbnails: ["a": photo, "b": jpeg, "c": other])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(result.analyzedCount, 3)
        XCTAssertEqual(result.unavailableCount, 0)
        let dups = duplicates(result)
        XCTAssertEqual(dups.count, 1)
        XCTAssertEqual(dups.first?.asset.id, "b")
        XCTAssertEqual(dups.first?.keeperID, "a")
        XCTAssertTrue(dups.first?.reason.hasPrefix("Near-duplicate") ?? false)
        // The checkerboard is in no group, and is not the keeper.
        XCTAssertFalse(result.suggestions.contains { $0.id == "a" })
    }

    func test_networkOff_neverRequestsNetworkPreview() async throws {
        let lib = FakePhotoLibrary(assets: [info("a", size: 1)],
                                   networkOnlyThumbnails: ["a": FixtureImages.noisePattern(seed: 1)])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: false) { _ in }
        XCTAssertEqual(result.analyzedCount, 0)
        XCTAssertEqual(result.unavailableCount, 1)
        let net = await lib.networkThumbnailRequests
        XCTAssertTrue(net.isEmpty)
    }

    func test_networkOn_usesNetworkPreview() async throws {
        let lib = FakePhotoLibrary(assets: [info("a", size: 1)],
                                   networkOnlyThumbnails: ["a": FixtureImages.noisePattern(seed: 1)])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(result.analyzedCount, 1)
        XCTAssertEqual(result.unavailableCount, 0)
        let net = await lib.networkThumbnailRequests
        XCTAssertEqual(net, ["a": 1])
    }

    func test_jpegCopyAtPoint21_autoTicked_endToEnd() async throws {
        // seed 2 at JPEG q0.5 measures ~0.21: inside the auto-tick bound (0.25) since "more to Delete".
        let photo = FixtureImages.noisePattern(seed: 2)
        let lib = FakePhotoLibrary(
            assets: [info("a", offset: 0, size: 1000), info("b", offset: 1, size: 800)],
            thumbnails: ["a": photo, "b": FixtureImages.jpegRoundTrip(photo, quality: 0.5)])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        let dups = duplicates(result)
        XCTAssertEqual(dups.map(\.id), ["b"])
        XCTAssertTrue(dups.first?.reason.hasPrefix("Near-duplicate") ?? false, dups.first?.reason ?? "")
        XCTAssertEqual(dups.first?.startsTicked, true)
    }

    func test_blackFrame_isTickedDarkClutter() async throws {
        let lib = FakePhotoLibrary(assets: [info("a", size: 1)], thumbnails: ["a": FixtureImages.solid(gray: 0)])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(result.suggestions.map(\.id), ["a"])
        XCTAssertEqual(result.suggestions.first?.kind, .clutter(.dark))
        XCTAssertEqual(result.suggestions.first?.startsTicked, true)
        XCTAssertNil(result.suggestions.first?.keeperID)
        XCTAssertNotNil(result.quality["a"])
        XCTAssertTrue(result.keepers.isEmpty)
    }

    func test_screenshot_isMaybeScreenshot() async throws {
        let shot = AssetInfo(id: "s", creationDate: t0, modificationDate: t0, mediaType: .image,
                             pixelWidth: 512, pixelHeight: 512, fileSize: 1, isFavorite: false, isScreenshot: true,
                             isInUserAlbum: false, hasAdjustments: false)
        let lib = FakePhotoLibrary(assets: [shot], thumbnails: ["s": FixtureImages.noisePattern(seed: 5)])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(result.suggestions.first?.kind, .clutter(.screenshot))
        XCTAssertEqual(result.suggestions.first?.startsTicked, false)
    }

    func test_cachedAnalysisWithoutQuality_rereadsPreviewOnce() async throws {
        let photo = FixtureImages.noisePattern(seed: 1)
        let (fp, hash, _) = try await VisionWorker().analyse(photo)
        let cache = try AnalysisCache(path: ":memory:")
        let row = CachedAnalysis(assetID: "a", modificationDate: t0, dHash: hash, featurePrint: fp, sha256: nil)
        try cache.upsert(row)
        let lib = FakePhotoLibrary(assets: [info("a", size: 1)], thumbnails: ["a": photo])
        let p = try pipeline(lib, cache: cache)
        let r1 = try await p.run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(r1.analyzedCount, 1)
        XCTAssertEqual(r1.unavailableCount, 0)
        XCTAssertNotNil(r1.quality["a"])
        let r2 = try await p.run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertNotNil(r2.quality["a"])
        let requests = await lib.thumbnailRequests
        XCTAssertEqual(requests, ["a": 1])
        let after = try cache.fetch(assetID: "a", modificationDate: t0)
        XCTAssertEqual(after?.dHash, hash)
        XCTAssertEqual(after?.featurePrint, fp)
    }

    func test_cachedAnalysisWithoutQuality_unreadablePreview_stillAnalysed() async throws {
        let photo = FixtureImages.noisePattern(seed: 1)
        let (fp, hash, _) = try await VisionWorker().analyse(photo)
        let cache = try AnalysisCache(path: ":memory:")
        try cache.upsert(CachedAnalysis(assetID: "a", modificationDate: t0, dHash: hash, featurePrint: fp, sha256: nil))
        let lib = FakePhotoLibrary(assets: [info("a", size: 1)], networkOnlyThumbnails: ["a": photo])
        let result = try await pipeline(lib, cache: cache).run(range: range, allowNetworkPreviews: false) { _ in }
        XCTAssertEqual(result.analyzedCount, 1)
        XCTAssertEqual(result.unavailableCount, 0)
        XCTAssertNil(result.quality["a"])
        XCTAssertTrue(result.suggestions.isEmpty)
    }

    func test_secondRun_usesCache_noThumbnailRequests() async throws {
        let photo = FixtureImages.noisePattern(seed: 1)
        let lib = FakePhotoLibrary(assets: [info("a", size: 1), info("b", offset: 1, size: 2)],
                                   thumbnails: ["a": photo, "b": photo])
        let cache = try AnalysisCache(path: ":memory:")
        let p = try pipeline(lib, cache: cache)
        _ = try await p.run(range: range, allowNetworkPreviews: true) { _ in }
        let first = await lib.thumbnailRequests
        XCTAssertEqual(first, ["a": 1, "b": 1])
        let result = try await p.run(range: range, allowNetworkPreviews: true) { _ in }
        let second = await lib.thumbnailRequests
        XCTAssertEqual(second, first)
        XCTAssertEqual(result.analyzedCount, 2)
        XCTAssertEqual(duplicates(result).count, 1)
    }

    func test_missingThumbnail_countsUnavailable() async throws {
        let lib = FakePhotoLibrary(assets: [info("a", size: 1), info("gone", offset: 1, size: 2)],
                                   thumbnails: ["a": FixtureImages.gradient()])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(result.unavailableCount, 1)
        XCTAssertEqual(result.analyzedCount, 1)
        XCTAssertTrue(duplicates(result).isEmpty)
    }

    func test_originalsOnlyFetchedForExactCandidates() async throws {
        let same = FixtureImages.noisePattern(seed: 3)
        let bytes = Data(repeating: 7, count: 64)
        let lib = FakePhotoLibrary(
            assets: [info("x1", offset: 0, w: 100, h: 100, size: 64), info("x2", offset: 1, w: 100, h: 100, size: 64),
                     info("u1", offset: 2, w: 101, h: 100, size: 10), info("u2", offset: 3, w: 102, h: 100, size: 11)],
            thumbnails: ["x1": same, "x2": same, "u1": FixtureImages.checkerboard(), "u2": FixtureImages.gradient()],
            originals: ["x1": bytes, "x2": bytes])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        let originals = await lib.originalRequests
        XCTAssertEqual(originals, ["x1": 1, "x2": 1])
        let dups = duplicates(result)
        XCTAssertEqual(dups.count, 1)
        XCTAssertEqual(dups.first?.reason, "Exact duplicate of a photo you're keeping")
    }

    func test_cancellation_throwsCancellationError() async throws {
        let ids = (0..<20).map { "id\($0)" }
        let img = FixtureImages.gradient()
        let lib = FakePhotoLibrary(assets: ids.enumerated().map { info($1, offset: Double($0), size: Int64($0)) },
                                   thumbnails: Dictionary(uniqueKeysWithValues: ids.map { ($0, img) }))
        let p = try pipeline(lib, maxConcurrency: 1)
        let range = self.range
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await p.run(range: range, allowNetworkPreviews: true) { _ in }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
        }
    }

    func test_overlappingRuns_neverDeadlock() async throws {
        let images = (1...4).map { FixtureImages.noisePattern(seed: UInt64($0)) }
        let ids = (0..<40).map { "id\($0)" }
        let lib = FakePhotoLibrary(
            assets: ids.enumerated().map { info($1, offset: Double($0), size: Int64($0 + 1)) },
            thumbnails: Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, images[$0 % images.count]) }))
        let p = try pipeline(lib)
        let range = self.range
        let outcome = try await withTimeout(30) { () -> (Int, Int, Int) in
            let cancelledA = Task { try await p.run(range: range, allowNetworkPreviews: true) { _ in } }
            let cancelledB = Task { try await p.run(range: range, allowNetworkPreviews: true) { _ in } }
            let kept = Task { try await p.run(range: range, allowNetworkPreviews: true) { _ in } }
            try await Task.sleep(for: .milliseconds(20))
            cancelledA.cancel()
            cancelledB.cancel()
            var cancellations = 0
            for t in [cancelledA, cancelledB] {
                do { _ = try await t.value } catch is CancellationError { cancellations += 1 }
            }
            let result = try await kept.value
            return (cancellations, result.analyzedCount, result.unavailableCount)
        }
        XCTAssertEqual(outcome.0, 2)
        XCTAssertEqual(outcome.1, 40)
        XCTAssertEqual(outcome.2, 0)
    }

    func test_progress_reachesTotal() async throws {
        let img = FixtureImages.gradient()
        let ids = ["a", "b", "c"]
        let lib = FakePhotoLibrary(assets: ids.enumerated().map { info($1, offset: Double($0), size: Int64($0)) },
                                   thumbnails: Dictionary(uniqueKeysWithValues: ids.map { ($0, img) }))
        let events = Box<[AnalysisProgress]>([])
        _ = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { p in events.mutate { $0.append(p) } }
        let all = events.get
        let fp = all.filter { $0.phase == .fingerprinting }
        XCTAssertGreaterThanOrEqual(fp.count, 3)
        XCTAssertEqual(fp.last, AnalysisProgress(processed: 3, total: 3, phase: .fingerprinting))
        XCTAssertTrue(all.contains { $0.phase == .checksumming })
        XCTAssertEqual(all.last?.phase, .grouping)
    }

    func test_run_reportsReadingLibraryFirst_andTimings() async throws {
        let img = FixtureImages.gradient()
        let lib = FakePhotoLibrary(assets: [info("a")], thumbnails: ["a": img])
        let events = Box<[AnalysisProgress]>([])
        let r = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { p in events.mutate { $0.append(p) } }
        XCTAssertEqual(events.get.first?.phase, .readingLibrary)
        XCTAssertEqual(r.timings.map(\.name), ["reading", "fingerprinting", "checksumming", "grouping"])
        XCTAssertTrue(r.timings.allSatisfy { $0.seconds >= 0 })
    }

    // MARK: - Embeddings and learned scoring

    private func embeddingPipeline(_ lib: FakePhotoLibrary, cache: AnalysisCache, embedder: FakeEmbedder) -> AnalysisPipeline {
        AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker(embedder: embedder), maxConcurrency: 2)
    }

    private func snapshot(pRemove: Float?, pair: Float? = nil, qualified: Bool = false,
                          protected: Set<String> = []) -> PreferenceSnapshot {
        PreferenceSnapshot(
            single: pRemove.map { SingleModel(fixedProbability: $0) },
            pair: pair.map { PairModel(fixedProbability: $0) },
            status: PreferenceStatus(trainKeep: 20, trainRemove: 20, deliberatePairs: 0,
                                     suggestionsActive: pRemove != nil, qualified: qualified,
                                     pairActive: pair != nil, heldOutPrecision: nil),
            protectedKeeps: protected, generation: 7)
    }

    func test_embeddings_cachedAndReused() async throws {
        let lib = FakePhotoLibrary(assets: [info("a", size: 1), info("b", offset: 1, size: 2)],
                                   thumbnails: ["a": FixtureImages.gradient(), "b": FixtureImages.checkerboard()])
        let cache = try AnalysisCache(path: ":memory:")
        let embedder = FakeEmbedder()
        let p = embeddingPipeline(lib, cache: cache, embedder: embedder)
        let r1 = try await p.run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(embedder.calls, 2)
        XCTAssertEqual(r1.embeddings.count, 2)
        XCTAssertEqual(r1.features["a"]?.count, 526)
        let r2 = try await p.run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(embedder.calls, 2)
        XCTAssertEqual(r2.embeddings.count, 2)
        let requests = await lib.thumbnailRequests
        XCTAssertEqual(requests, ["a": 1, "b": 1])
    }

    func test_cachedWithoutEmbedding_readsPreviewOnce() async throws {
        let photo = FixtureImages.noisePattern(seed: 1)
        let cache = try AnalysisCache(path: ":memory:")
        // Analysis and quality cached by an earlier run with no embedder.
        let lib = FakePhotoLibrary(assets: [info("a", size: 1)], thumbnails: ["a": photo])
        _ = try await pipeline(lib, cache: cache).run(range: range, allowNetworkPreviews: true) { _ in }
        let before = await lib.thumbnailRequests
        XCTAssertEqual(before, ["a": 1])
        let embedder = FakeEmbedder()
        let r = try await embeddingPipeline(lib, cache: cache, embedder: embedder)
            .run(range: range, allowNetworkPreviews: true) { _ in }
        let after = await lib.thumbnailRequests
        XCTAssertEqual(after, ["a": 2])
        XCTAssertEqual(embedder.calls, 1)
        XCTAssertNotNil(r.embeddings["a"])
        // Cached analysis without quality and without embedding: still a single preview read.
        let cache2 = try AnalysisCache(path: ":memory:")
        let (fp, hash, _) = try await VisionWorker().analyse(photo)
        try cache2.upsert(CachedAnalysis(assetID: "a", modificationDate: t0, dHash: hash, featurePrint: fp, sha256: nil))
        let lib2 = FakePhotoLibrary(assets: [info("a", size: 1)], thumbnails: ["a": photo])
        let embedder2 = FakeEmbedder()
        let r2 = try await embeddingPipeline(lib2, cache: cache2, embedder: embedder2)
            .run(range: range, allowNetworkPreviews: true) { _ in }
        let reads = await lib2.thumbnailRequests
        XCTAssertEqual(reads, ["a": 1])
        XCTAssertNotNil(r2.quality["a"])
        XCTAssertNotNil(r2.embeddings["a"])
    }

    func test_noEmbedder_resultMatchesM2() async throws {
        let photo = FixtureImages.noisePattern(seed: 1)
        let assets = [info("a", offset: 0, size: 1000), info("b", offset: 1, size: 800), info("c", offset: 2, size: 5)]
        let thumbs = ["a": photo, "b": FixtureImages.jpegRoundTrip(photo, quality: 0.5), "c": FixtureImages.solid(gray: 0)]
        let base = try await pipeline(FakePhotoLibrary(assets: assets, thumbnails: thumbs))
            .run(range: range, allowNetworkPreviews: true) { _ in }
        let withSnap = try await pipeline(FakePhotoLibrary(assets: assets, thumbnails: thumbs))
            .run(range: range, allowNetworkPreviews: true, preference: snapshot(pRemove: 0.95, pair: 0.9, qualified: true)) { _ in }
        XCTAssertTrue(withSnap.embeddings.isEmpty)
        XCTAssertTrue(withSnap.features.isEmpty)
        XCTAssertEqual(withSnap.preferenceGeneration, 7)
        XCTAssertNil(base.preferenceGeneration)
        func key(_ r: AnalysisResult) -> [String] {
            r.suggestions.map { "\($0.id)|\($0.keeperID ?? "-")|\($0.reason)|\($0.startsTicked)|\($0.kind)" }
        }
        XCTAssertEqual(key(withSnap), key(base))
        XCTAssertFalse(base.suggestions.isEmpty)
    }

    func test_learnedSuggestion_appearsForUngroupedPhoto() async throws {
        let lib = FakePhotoLibrary(assets: [info("a", size: 1)], thumbnails: ["a": FixtureImages.checkerboard(cells: 16)])
        let embedder = FakeEmbedder()
        let r = try await embeddingPipeline(lib, cache: try AnalysisCache(path: ":memory:"), embedder: embedder)
            .run(range: range, allowNetworkPreviews: true, preference: snapshot(pRemove: 0.95)) { _ in }
        let learned = r.suggestions.filter { $0.kind == .learned }
        XCTAssertEqual(learned.map(\.id), ["a"])
        XCTAssertEqual(learned.first?.startsTicked, false)  // not qualified
        // No snapshot: no learned suggestion.
        let none = try await embeddingPipeline(lib, cache: try AnalysisCache(path: ":memory:"), embedder: embedder)
            .run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertTrue(none.suggestions.filter { $0.kind == .learned }.isEmpty)
    }

    func test_protectedKeep_notSuggested() async throws {
        let lib = FakePhotoLibrary(assets: [info("a", size: 1)], thumbnails: ["a": FixtureImages.checkerboard(cells: 16)])
        let r = try await embeddingPipeline(lib, cache: try AnalysisCache(path: ":memory:"), embedder: FakeEmbedder())
            .run(range: range, allowNetworkPreviews: true, preference: snapshot(pRemove: 0.95, protected: ["a"])) { _ in }
        XCTAssertTrue(r.suggestions.filter { $0.kind == .learned }.isEmpty)
    }

    func test_pairPreference_reachesRecommender() async throws {
        let photo = FixtureImages.noisePattern(seed: 1)
        let jpeg = FixtureImages.jpegRoundTrip(photo, quality: 0.5)
        func run(pair: Float?) async throws -> AnalysisResult {
            let lib = FakePhotoLibrary(
                assets: [info("a", offset: 0, size: 1000), info("b", offset: 1, size: 800)],
                thumbnails: ["a": photo, "b": jpeg])
            return try await embeddingPipeline(lib, cache: try AnalysisCache(path: ":memory:"), embedder: FakeEmbedder())
                .run(range: range, allowNetworkPreviews: true, preference: snapshot(pRemove: nil, pair: pair)) { _ in }
        }
        // A fixed-probability pair model is asymmetric-blind, so check that the pair step decided (reason text).
        let base = duplicates(try await run(pair: nil))
        XCTAssertFalse(base.first?.reason.contains("you usually prefer") ?? true, base.first?.reason ?? "")
        let learned = duplicates(try await run(pair: 1.0))
        XCTAssertEqual(learned.count, 1)
        XCTAssertTrue(learned.first?.reason.contains("you usually prefer shots like the kept one") ?? false,
                      learned.first?.reason ?? "")
    }

    // MARK: - Semantic categories and habits

    private func axis(_ i: Int) -> [Float] {
        var v = [Float](repeating: 0, count: 512)
        v[i] = 1
        return v
    }

    /// document = axis 0, normal = axis 1; paired with the fake embedder.
    private func classifier() -> SemanticClassifier {
        SemanticClassifier(prompts: SemanticPrompts(embedderID: "fake-embedder@1", promptVersion: 1, temperature: 100, prompts: [
            .init(category: "document", text: "d", vector: axis(0)),
            .init(category: "normal", text: "n", vector: axis(1)),
        ]), embedderID: "fake-embedder@1")!
    }

    private func semanticPipeline(_ lib: FakePhotoLibrary, cache: AnalysisCache, vector: [Float],
                                  semantic: SemanticClassifier?) -> AnalysisPipeline {
        AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker(embedder: ConstEmbedder(vector)),
                         semantic: semantic, maxConcurrency: 2)
    }

    private func docLib() -> FakePhotoLibrary {
        FakePhotoLibrary(assets: [info("a", size: 1)], thumbnails: ["a": FixtureImages.checkerboard(cells: 16)])
    }

    func test_pipeline_noSemantic_identicalToBefore() async throws {
        let lib = docLib()
        let a = try await semanticPipeline(lib, cache: try AnalysisCache(path: ":memory:"), vector: axis(0), semantic: nil)
            .run(range: range, allowNetworkPreviews: true) { _ in }
        let b = try await embeddingPipeline(lib, cache: try AnalysisCache(path: ":memory:"), embedder: FakeEmbedder())
            .run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertTrue(a.semantic.isEmpty)
        XCTAssertTrue(a.habits.isEmpty)
        XCTAssertEqual(a.suggestions.map(\.kind), b.suggestions.map(\.kind))
        XCTAssertEqual(a.suggestions.map(\.startsTicked), b.suggestions.map(\.startsTicked))
        XCTAssertEqual(a.suggestions.map(\.reason), b.suggestions.map(\.reason))
    }

    func test_pipeline_semanticCategoryFromEmbedding() async throws {
        let r = try await semanticPipeline(docLib(), cache: try AnalysisCache(path: ":memory:"), vector: axis(0),
                                           semantic: classifier())
            .run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(r.semantic["a"]?.category, .document)
        let s = try XCTUnwrap(r.suggestions.first { $0.id == "a" })
        XCTAssertEqual(s.kind, .clutter(.document))
        XCTAssertEqual(s.reason, "Document")
        XCTAssertFalse(s.startsTicked)
    }

    private func recordLabels(_ cache: AnalysisCache, count: Int, remove: Bool = true, version: Int = PreferenceFeatures.version(forEmbedder: "fake-embedder@1"),
                              prefix: String = "l") async throws {
        for i in 0..<count {
            try await cache.recordLabelAsync(assetID: "\(prefix)\(i)", isRemove: remove, source: "train",
                                             features: FeatureSnapshot(version: version, values: axis(0) + [0, 0, 0]))
        }
    }

    func test_pipeline_habitFromLabels() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        try await recordLabels(cache, count: 8)
        let r = try await semanticPipeline(docLib(), cache: cache, vector: axis(0), semantic: classifier())
            .run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(r.habits, [.document])
        let s = try XCTUnwrap(r.suggestions.first { $0.id == "a" })
        XCTAssertTrue(s.startsTicked)
        XCTAssertEqual(s.reason, "Document · you usually remove these")
    }

    func test_staleSnapshotLabels_ignored() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        try await recordLabels(cache, count: 8, version: PreferenceFeatures.mobileCLIPVersion)
        let r = try await semanticPipeline(docLib(), cache: cache, vector: axis(0), semantic: classifier())
            .run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertTrue(r.habits.isEmpty)
        XCTAssertEqual(r.suggestions.first { $0.id == "a" }?.startsTicked, false)
    }

    func test_habit_protectedKeepFromLabels_notTicked() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        try await recordLabels(cache, count: 8)
        try await cache.recordLabelAsync(assetID: "a", isRemove: false, source: "train", features: nil)
        let r = try await semanticPipeline(docLib(), cache: cache, vector: axis(0), semantic: classifier())
            .run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(r.suggestions.first { $0.id == "a" }?.startsTicked, false)
    }

    /// screen = axis 0, normal = axis 1.
    private func screenClassifier() -> SemanticClassifier {
        SemanticClassifier(prompts: SemanticPrompts(embedderID: "fake-embedder@1", promptVersion: 1, temperature: 100, prompts: [
            .init(category: "screen", text: "s", vector: axis(0)),
            .init(category: "normal", text: "n", vector: axis(1)),
        ]), embedderID: "fake-embedder@1")!
    }

    func test_habit_demotedItemOfHabitCategory_staysUnticked() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        try await recordLabels(cache, count: 8)
        let r = try await semanticPipeline(docLib(), cache: cache, vector: axis(0), semantic: screenClassifier())
            .run(range: range, allowNetworkPreviews: true,
                 preference: snapshot(pRemove: 0.01, qualified: true)) { _ in }
        XCTAssertEqual(r.habits, [.screen])
        let s = try XCTUnwrap(r.suggestions.first { $0.id == "a" })
        XCTAssertEqual(s.kind, .clutter(.screen))
        XCTAssertFalse(s.startsTicked)
        XCTAssertEqual(s.reason, "Photo of a screen · you often keep photos like this")
    }

    func test_protectedKeeps_snapshotWins_labelsNotRead() async throws {
        let called = Box(false)
        let p = try await AnalysisPipeline.protectedKeeps(snapshot: ["x"]) { called.mutate { $0 = true }; return [:] }
        XCTAssertEqual(p, ["x"])
        XCTAssertFalse(called.get)
    }

    func test_protectedKeeps_fromLabels_keepsOnly() async throws {
        let p = try await AnalysisPipeline.protectedKeeps(snapshot: nil) { ["k": false, "r": true] }
        XCTAssertEqual(p, ["k"])
    }

    func test_protectedKeeps_readFailure_isNil_soHabitIsSkipped() async throws {
        struct Boom: Error {}
        let p = try await AnalysisPipeline.protectedKeeps(snapshot: nil) { throw Boom() }
        XCTAssertNil(p)
    }

    func test_protectedKeeps_cancellation_isRethrown() async {
        do {
            _ = try await AnalysisPipeline.protectedKeeps(snapshot: nil) { throw CancellationError() }
            XCTFail("expected CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("\(error)")
        }
    }
}
