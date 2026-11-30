import CoreGraphics
import XCTest
import AnalysisKit
import CleanUpFeature
import HalcyonStore
import LibraryKit
import LibraryKitTesting
import Recommender
import TestSupport

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&value); lock.unlock() }
    var get: T { lock.lock(); defer { lock.unlock() }; return value }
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
        XCTAssertEqual(result.suggestions.count, 1)
        XCTAssertEqual(result.suggestions.first?.asset.id, "b")
        XCTAssertEqual(result.suggestions.first?.keeperID, "a")
        XCTAssertTrue(result.suggestions.first?.reason.hasPrefix("Near-duplicate") ?? false)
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

    func test_loosePair_suggestedUnticked_endToEnd() async throws {
        // seed 2 at JPEG q0.5 measures ~0.21: within the grouping bound, outside the auto-tick bound.
        let photo = FixtureImages.noisePattern(seed: 2)
        let lib = FakePhotoLibrary(
            assets: [info("a", offset: 0, size: 1000), info("b", offset: 1, size: 800)],
            thumbnails: ["a": photo, "b": FixtureImages.jpegRoundTrip(photo, quality: 0.5)])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(result.suggestions.map(\.id), ["b"])
        XCTAssertEqual(result.suggestions.first?.reason, "Similar to a photo you're keeping")
        XCTAssertEqual(result.suggestions.first?.startsTicked, false)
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
        XCTAssertEqual(result.suggestions.count, 1)
    }

    func test_missingThumbnail_countsUnavailable() async throws {
        let lib = FakePhotoLibrary(assets: [info("a", size: 1), info("gone", offset: 1, size: 2)],
                                   thumbnails: ["a": FixtureImages.gradient()])
        let result = try await pipeline(lib).run(range: range, allowNetworkPreviews: true) { _ in }
        XCTAssertEqual(result.unavailableCount, 1)
        XCTAssertEqual(result.analyzedCount, 1)
        XCTAssertTrue(result.suggestions.isEmpty)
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
        XCTAssertEqual(result.suggestions.count, 1)
        XCTAssertEqual(result.suggestions.first?.reason, "Exact duplicate of a photo you're keeping")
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
}
