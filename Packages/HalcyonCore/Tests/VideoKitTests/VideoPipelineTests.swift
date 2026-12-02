@preconcurrency import AVFoundation
import CoreGraphics
import XCTest
import AnalysisKit
import HalcyonStore
import LibraryKit
import LibraryKitTesting
import Recommender
import TestSupport
@testable import VideoKit

/// Wraps a library; `lowQualityVideo` suspends until the task is cancelled (never returns an asset).
private actor StallingLibrary: PhotoLibrary {
    let base: FakePhotoLibrary
    private(set) var started = 0
    init(base: FakePhotoLibrary) { self.base = base }
    nonisolated func authorizationStatus() -> AuthStatus { .authorized }
    func requestAuthorization() async -> AuthStatus { .authorized }
    func assets(in range: DateRange, mediaTypes: Set<MediaType>) async throws -> [AssetInfo] {
        try await base.assets(in: range, mediaTypes: mediaTypes)
    }
    func assets(withIDs ids: [String]) async throws -> [AssetInfo] { try await base.assets(withIDs: ids) }
    func thumbnail(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage? {
        try await base.thumbnail(for: id, maxPixel: maxPixel, allowNetwork: allowNetwork)
    }
    func originalSHA256(for id: String) async throws -> Data { try await base.originalSHA256(for: id) }
    func lowQualityVideo(for id: String, allowNetwork: Bool, timeout: TimeInterval) async throws -> sending AVAsset? {
        started += 1
        while true {
            try await Task.sleep(for: .seconds(60))
        }
    }
    func playerItem(for id: String) async throws -> sending AVPlayerItem { throw LibraryError.unavailable(id: id) }
    func delete(ids: [String]) async throws -> Set<String> { [] }
}

/// Delegates to a fake but records the peak number of concurrent `lowQualityVideo` calls.
private actor PeakLibrary: PhotoLibrary {
    let base: FakePhotoLibrary
    private var inFlight = 0
    private(set) var peak = 0
    init(base: FakePhotoLibrary) { self.base = base }
    nonisolated func authorizationStatus() -> AuthStatus { .authorized }
    func requestAuthorization() async -> AuthStatus { .authorized }
    func assets(in range: DateRange, mediaTypes: Set<MediaType>) async throws -> [AssetInfo] {
        try await base.assets(in: range, mediaTypes: mediaTypes)
    }
    func assets(withIDs ids: [String]) async throws -> [AssetInfo] { try await base.assets(withIDs: ids) }
    func thumbnail(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage? {
        try await base.thumbnail(for: id, maxPixel: maxPixel, allowNetwork: allowNetwork)
    }
    func originalSHA256(for id: String) async throws -> Data { try await base.originalSHA256(for: id) }
    func lowQualityVideo(for id: String, allowNetwork: Bool, timeout: TimeInterval) async throws -> sending AVAsset? {
        inFlight += 1
        peak = max(peak, inFlight)
        defer { inFlight -= 1 }
        try await Task.sleep(for: .milliseconds(150))
        return try await base.lowQualityVideo(for: id, allowNetwork: allowNetwork, timeout: timeout)
    }
    func playerItem(for id: String) async throws -> sending AVPlayerItem { throw LibraryError.unavailable(id: id) }
    func delete(ids: [String]) async throws -> Set<String> { [] }
}

final class VideoPipelineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private var range: DateRange { DateRange(start: t0.addingTimeInterval(-100_000), end: t0.addingTimeInterval(100_000)) }

    private func info(_ id: String, at offset: TimeInterval, duration: TimeInterval, size: Int64? = 1000) -> AssetInfo {
        AssetInfo(id: id, creationDate: t0.addingTimeInterval(offset), modificationDate: nil, mediaType: .video,
                  pixelWidth: 64, pixelHeight: 64, fileSize: size, isFavorite: false, isScreenshot: false,
                  isInUserAlbum: false, hasAdjustments: false, duration: duration)
    }

    private func clip(_ gray: Double, seconds: Double) async throws -> URL {
        let url = try await VideoFixtures.clip(of: Array(repeating: FixtureImages.solid(gray: gray, size: 64), count: 16),
                                               seconds: seconds)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func pipeline(_ library: any PhotoLibrary, cache: AnalysisCache? = nil, timeout: TimeInterval = 60) throws -> VideoPipeline {
        VideoPipeline(library: library, cache: try cache ?? AnalysisCache(path: ":memory:"), worker: VisionWorker(),
                      semantic: nil, sampleTimeout: timeout)
    }

    func test_onlyCandidatesSampled() async throws {
        let a = info("a", at: 0, duration: 10)
        let url = try await clip(0.5, seconds: 10)
        let lib = FakePhotoLibrary(assets: [a], thumbnails: ["a": FixtureImages.checkerboard()], videos: ["a": url])
        let r = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        let reqs = await lib.videoRequests
        XCTAssertTrue(reqs.isEmpty)
        XCTAssertEqual(r.analyzedCount, 1)
        XCTAssertEqual(r.notCheckedInside, 0)
        XCTAssertEqual(r.signals["a"]?.sampled, false)
    }

    func test_videoRun_reportsReadingLibraryFirst_andTimings() async throws {
        let a = info("a", at: 0, duration: 10)
        let lib = FakePhotoLibrary(assets: [a], thumbnails: ["a": FixtureImages.checkerboard()])
        let first = LockedFirst()
        let r = try await pipeline(lib).run(range: range, allowNetwork: false, onProgress: { first.set($0.phase) })
        XCTAssertEqual(first.value, .readingLibrary)
        XCTAssertEqual(r.timings.map(\.name), ["reading", "poster", "sampling", "grouping"])
        XCTAssertTrue(r.timings.allSatisfy { $0.seconds >= 0 })
    }

    func test_neighbourWithin900s_isSampled() async throws {
        let a = info("a", at: 0, duration: 10), b = info("b", at: 899, duration: 10), c = info("c", at: 5000, duration: 10)
        let url = try await clip(0.5, seconds: 10)
        let img = FixtureImages.checkerboard()
        let lib = FakePhotoLibrary(assets: [a, b, c], thumbnails: ["a": img, "b": img, "c": img],
                                   videos: ["a": url, "b": url, "c": url])
        _ = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        let reqs = await lib.videoRequests
        XCTAssertEqual(Set(reqs.keys), ["a", "b"])
    }

    func test_neighbourWithDifferentPoster_isNotSampled() async throws {
        let a = info("a", at: 0, duration: 10), b = info("b", at: 100, duration: 10)
        let url = try await clip(0.5, seconds: 10)
        let lib = FakePhotoLibrary(assets: [a, b],
                                   thumbnails: ["a": FixtureImages.checkerboard(), "b": FixtureImages.solid(gray: 0.9, size: 64)],
                                   videos: ["a": url, "b": url])
        let r = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        let reqs = await lib.videoRequests
        XCTAssertTrue(reqs.isEmpty)
        XCTAssertEqual(r.analyzedCount, 2)
        XCTAssertNotNil(r.signals["a"]?.posterQuality)
    }

    func test_duplicateClips_passGate_sampled_copyTicked() async throws {
        let a = info("a", at: 0, duration: 10), b = info("b", at: 0.5, duration: 10)
        let url = try await clip(0.5, seconds: 10)
        let img = FixtureImages.checkerboard()
        let lib = FakePhotoLibrary(assets: [a, b], thumbnails: ["a": img, "b": img], videos: ["a": url, "b": url])
        let r = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        let reqs = await lib.videoRequests
        XCTAssertEqual(Set(reqs.keys), ["a", "b"])
        XCTAssertEqual(r.signals["a"]?.frames.count, 4)
        XCTAssertEqual(r.signals["b"]?.frames.count, 4)
        let s = try XCTUnwrap(r.suggestions.first)
        XCTAssertEqual(r.suggestions.count, 1)
        XCTAssertEqual(s.kind, .video(.exactDuplicate))
        XCTAssertTrue(s.startsTicked)
    }

    func test_dHashOnlyGate_isSampled() async throws {
        let (x, y) = (FixtureImages.noisePattern(seed: 3), FixtureImages.blurred(FixtureImages.noisePattern(seed: 3), radius: 8))
        let a = info("a", at: 0, duration: 10), b = info("b", at: 100, duration: 10)
        let worker = VisionWorker()
        let px = try await worker.analyse(x), py = try await worker.analyse(y)
        XCTAssertGreaterThan(px.featurePrint.distance(to: py.featurePrint), VideoThresholds.takePosterGate)
        XCTAssertLessThanOrEqual(PerceptualHash.hamming(px.dHash, py.dHash), VideoThresholds.takePosterHashGate)
        let url = try await clip(0.5, seconds: 10)
        let lib = FakePhotoLibrary(assets: [a, b], thumbnails: ["a": x, "b": y], videos: ["a": url, "b": url])
        _ = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        let reqs = await lib.videoRequests
        XCTAssertEqual(Set(reqs.keys), ["a", "b"])
    }

    func test_cancelDuringPosterPhase_throwsPromptly() async throws {
        let assets = (0..<40).map { info("v\($0)", at: Double($0) * 5000, duration: 10) }
        let img = FixtureImages.checkerboard()
        let lib = FakePhotoLibrary(assets: assets, thumbnails: Dictionary(uniqueKeysWithValues: assets.map { ($0.id, img) }))
        let p = try pipeline(lib)
        let range = Self.wideRange(t0)
        let task = Task { try await p.run(range: range, allowNetwork: true, onProgress: { _ in }) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        let t = Date()
        do { _ = try await task.value; XCTFail("expected cancellation") } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(t), 2)
    }

    private static func wideRange(_ t0: Date) -> DateRange {
        DateRange(start: t0.addingTimeInterval(-100_000), end: t0.addingTimeInterval(40 * 5000 + 100_000))
    }

    func test_sampled_usesFourFrames() async throws {
        let a = info("a", at: 0, duration: 2)
        let url = try await clip(0.5, seconds: 2)
        let lib = FakePhotoLibrary(assets: [a], thumbnails: ["a": FixtureImages.checkerboard()], videos: ["a": url])
        let r = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        XCTAssertEqual(r.signals["a"]?.frames.count, 4)
    }

    func test_offline_noTicks_duplicateMaybe() async throws {
        let a = info("a", at: 0, duration: 10), b = info("b", at: 0.5, duration: 10)
        let url = try await clip(0.5, seconds: 10)
        let img = FixtureImages.checkerboard()
        let lib = FakePhotoLibrary(assets: [a, b], thumbnails: ["a": img, "b": img],
                                   videos: ["a": url, "b": url], iCloudOnlyVideos: ["a", "b"])
        let r = try await pipeline(lib).run(range: range, allowNetwork: false, onProgress: { _ in })
        XCTAssertEqual(r.notCheckedInside, 2)
        XCTAssertEqual(r.analyzedCount, 2)
        XCTAssertFalse(r.suggestions.isEmpty)
        XCTAssertTrue(r.suggestions.allSatisfy { !$0.startsTicked })
        XCTAssertTrue(r.suggestions.contains { $0.reason.contains("not checked inside") })
    }

    func test_offline_flagsPerVideoIDs() async throws {
        let a = info("a", at: 0, duration: 10), b = info("b", at: 0.5, duration: 10), c = info("c", at: 90_000, duration: 20)
        let url = try await clip(0.5, seconds: 10)
        let img = FixtureImages.checkerboard()
        let lib = FakePhotoLibrary(assets: [a, b, c], thumbnails: ["a": img, "b": img, "c": img],
                                   videos: ["a": url, "b": url, "c": url], iCloudOnlyVideos: ["a", "b"])
        let r = try await pipeline(lib).run(range: range, allowNetwork: false, onProgress: { _ in })
        XCTAssertEqual(r.notCheckedInsideIDs, ["a", "b"])
        XCTAssertEqual(r.notCheckedInside, 2)
        XCTAssertFalse(r.stoppedFetchingEarly)
    }

    func test_offline_stopsRequestingAfterThreeFailures() async throws {
        let assets = (0..<8).map { info("v\($0)", at: Double($0), duration: 10) }
        let url = try await clip(0.5, seconds: 10)
        let img = FixtureImages.checkerboard()
        let ids = assets.map(\.id)
        let lib = FakePhotoLibrary(assets: assets, thumbnails: Dictionary(uniqueKeysWithValues: ids.map { ($0, img) }),
                                   videos: Dictionary(uniqueKeysWithValues: ids.map { ($0, url) }), iCloudOnlyVideos: Set(ids))
        let cache = try AnalysisCache(path: ":memory:")
        let r = try await pipeline(lib, cache: cache).run(range: range, allowNetwork: false, onProgress: { _ in })
        let total = await lib.videoRequests.values.reduce(0, +)
        // 3 failures trip it; up to (maxConcurrentSampling - 1) requests may already be in flight.
        XCTAssertGreaterThanOrEqual(total, 3)
        XCTAssertLessThanOrEqual(total, 3 + VideoThresholds.maxConcurrentSampling - 1)
        XCTAssertTrue(r.stoppedFetchingEarly)
        XCTAssertEqual(r.notCheckedInside, 8)
        XCTAssertEqual(r.notCheckedInsideIDs, Set(ids))
        XCTAssertEqual(r.analyzedCount, 8)
        // Skipped ones are poster-only and not cached: a second run asks again.
        let r2 = try await pipeline(lib, cache: cache).run(range: range, allowNetwork: false, onProgress: { _ in })
        XCTAssertEqual(r2.notCheckedInside, 8)
    }

    func test_fetchBreaker_tripsAfterThreeConsecutive_successResets() {
        let breaker = FetchBreaker(limit: 3)
        breaker.record(success: false); breaker.record(success: false)
        XCTAssertFalse(breaker.isTripped)
        breaker.record(success: true)
        breaker.record(success: false); breaker.record(success: false)
        XCTAssertFalse(breaker.isTripped)
        breaker.record(success: false)
        XCTAssertTrue(breaker.isTripped)
        breaker.record(success: true)
        XCTAssertTrue(breaker.isTripped, "stays tripped for the rest of the run")
    }

    func test_offline_notCached_retriedNextRun() async throws {
        let a = info("a", at: 0, duration: 2)
        let url = try await clip(0.02, seconds: 2)
        let lib = FakePhotoLibrary(assets: [a], thumbnails: ["a": FixtureImages.solid(gray: 0.02, size: 64)],
                                   videos: ["a": url], iCloudOnlyVideos: ["a"])
        let p = try pipeline(lib)
        let r1 = try await p.run(range: range, allowNetwork: false, onProgress: { _ in })
        XCTAssertEqual(r1.notCheckedInside, 1)
        let r2 = try await p.run(range: range, allowNetwork: false, onProgress: { _ in })
        XCTAssertEqual(r2.notCheckedInside, 1)
        let n = await lib.videoRequests["a"]
        XCTAssertEqual(n, 2)
    }

    func test_cachedSecondRun_noRequests() async throws {
        let a = info("a", at: 0, duration: 2), b = info("b", at: 400, duration: 30)
        let url = try await clip(0.02, seconds: 2)
        let img = FixtureImages.solid(gray: 0.02, size: 64)
        let lib = FakePhotoLibrary(assets: [a, b], thumbnails: ["a": img, "b": img], videos: ["a": url, "b": url])
        let p = try pipeline(lib)
        let r1 = try await p.run(range: range, allowNetwork: true, onProgress: { _ in })
        XCTAssertEqual(r1.signals["a"]?.sampled, true)
        let first = await lib.videoRequests, thumbs = await lib.thumbnailRequests
        let r2 = try await p.run(range: range, allowNetwork: true, onProgress: { _ in })
        let again = await lib.videoRequests, thumbs2 = await lib.thumbnailRequests
        XCTAssertEqual(first, again)
        XCTAssertEqual(thumbs, thumbs2)
        XCTAssertEqual(r2.signals["a"], r1.signals["a"])
        XCTAssertEqual(r2.suggestions.map(\.id), r1.suggestions.map(\.id))
    }

    func test_unreadableCopy_cachedPosterOnly_notRetried() async throws {
        let a = info("a", at: 0, duration: 2)
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).mp4")
        let lib = FakePhotoLibrary(assets: [a], thumbnails: ["a": FixtureImages.checkerboard()], videos: ["a": bad])
        let p = try pipeline(lib)
        let r1 = try await p.run(range: range, allowNetwork: true, onProgress: { _ in })
        XCTAssertEqual(r1.notCheckedInside, 0)
        XCTAssertEqual(r1.signals["a"]?.sampled, false)
        let r2 = try await p.run(range: range, allowNetwork: true, onProgress: { _ in })
        XCTAssertEqual(r2.notCheckedInside, 0)
        let n = await lib.videoRequests["a"]
        XCTAssertEqual(n, 1)
    }

    func test_timedOutSample_notCached_countedNotChecked() async throws {
        let a = info("a", at: 0, duration: 2)
        let url = try await clip(0.02, seconds: 2)
        let lib = FakePhotoLibrary(assets: [a], thumbnails: ["a": FixtureImages.solid(gray: 0.02, size: 64)], videos: ["a": url])
        let p = try pipeline(lib, timeout: 0.0001)
        let r1 = try await p.run(range: range, allowNetwork: true, onProgress: { _ in })
        XCTAssertEqual(r1.notCheckedInside, 1)
        XCTAssertEqual(r1.signals["a"]?.sampled, false)
        _ = try await p.run(range: range, allowNetwork: true, onProgress: { _ in })
        let n = await lib.videoRequests["a"]
        XCTAssertEqual(n, 2)
    }

    func test_cancel_returnsPromptly() async throws {
        let a = info("a", at: 0, duration: 2), b = info("b", at: 1, duration: 2)
        let img = FixtureImages.checkerboard()
        let base = FakePhotoLibrary(assets: [a, b], thumbnails: ["a": img, "b": img])
        let lib = StallingLibrary(base: base)
        let p = try pipeline(lib)
        let range = self.range
        let task = Task { try await p.run(range: range, allowNetwork: true, onProgress: { _ in }) }
        for _ in 0..<200 {
            if await lib.started >= 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let started = await lib.started
        XCTAssertGreaterThanOrEqual(started, 1)
        let t = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(t), 2)
        // A following run is not blocked by the cancelled one.
        let again = Task { try await p.run(range: range, allowNetwork: true, onProgress: { _ in }) }
        try await Task.sleep(for: .milliseconds(200))
        let t2 = Date()
        again.cancel()
        do {
            _ = try await again.value
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(t2), 2)
    }

    func test_sampling_peakConcurrencyAtMostThree() async throws {
        let assets = (0..<5).map { info("v\($0)", at: Double($0), duration: 2) }
        let url = try await clip(0.5, seconds: 2)
        let img = FixtureImages.checkerboard()
        let base = FakePhotoLibrary(assets: assets, thumbnails: Dictionary(uniqueKeysWithValues: assets.map { ($0.id, img) }),
                                    videos: Dictionary(uniqueKeysWithValues: assets.map { ($0.id, url) }))
        let lib = PeakLibrary(base: base)
        _ = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        let peak = await lib.peak
        XCTAssertEqual(peak, 3)
        let reqs = await base.videoRequests
        XCTAssertEqual(reqs.count, 5)
    }

    func test_nilDuration_darkLongClip_neverTicked() async throws {
        // Unknown in Photos, 20 s in the file: the measured length keeps it from being "accidental".
        let nilInfo = AssetInfo(id: "n", creationDate: t0, modificationDate: nil, mediaType: .video, pixelWidth: 64,
                                pixelHeight: 64, fileSize: 10, isFavorite: false, isScreenshot: false,
                                isInUserAlbum: false, hasAdjustments: false, duration: nil)
        let other = info("o", at: 60, duration: 10)
        let url = try await clip(0.02, seconds: 20)
        let dark = FixtureImages.solid(gray: 0.02, size: 64)
        let lib = FakePhotoLibrary(assets: [nilInfo, other], thumbnails: ["n": dark, "o": dark], videos: ["n": url, "o": url])
        let r = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        XCTAssertEqual(r.signals["n"]?.sampled, true)
        XCTAssertEqual(try XCTUnwrap(r.signals["n"]).duration, 20, accuracy: 0.5)
        XCTAssertFalse(r.suggestions.contains { $0.id == "n" && $0.startsTicked })
        // Offline, unmeasurable: still never ticked, and not a candidate by itself.
        let alone = FakePhotoLibrary(assets: [nilInfo], thumbnails: ["n": dark], videos: ["n": url])
        let r2 = try await pipeline(alone).run(range: range, allowNetwork: false, onProgress: { _ in })
        XCTAssertTrue(r2.suggestions.allSatisfy { !$0.startsTicked })
        let reqs = await alone.videoRequests
        XCTAssertTrue(reqs.isEmpty)
    }

    func test_largest_sortedNilLast() async throws {
        let assets = [info("s", at: 0, duration: 10, size: 5), info("n", at: 1000, duration: 10, size: nil),
                      info("b", at: 2000, duration: 10, size: 50), info("m", at: 3000, duration: 10, size: 20)]
        let img = FixtureImages.checkerboard()
        let lib = FakePhotoLibrary(assets: assets, thumbnails: Dictionary(uniqueKeysWithValues: assets.map { ($0.id, img) }))
        let r = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { _ in })
        XCTAssertEqual(r.largest.map(\.id), ["b", "m", "s", "n"])
    }

    func test_accidentalFixture_endToEnd() async throws {
        let a = info("a", at: 0, duration: 2)
        let url = try await clip(0.02, seconds: 2)
        let lib = FakePhotoLibrary(assets: [a], thumbnails: ["a": FixtureImages.solid(gray: 0.02, size: 64)], videos: ["a": url])
        var phases: [VideoProgress.Phase] = []
        let box = PhaseBox()
        let r = try await pipeline(lib).run(range: range, allowNetwork: true, onProgress: { box.add($0.phase) })
        phases = box.values
        let s = try XCTUnwrap(r.suggestions.first { $0.id == "a" })
        XCTAssertTrue(s.startsTicked)
        XCTAssertEqual(s.kind, .video(.accidental))
        XCTAssertTrue(phases.contains(.poster) && phases.contains(.sampling) && phases.contains(.grouping))
        XCTAssertEqual(r.notCheckedInside, 0)
    }
}

private final class PhaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [VideoProgress.Phase] = []
    func add(_ p: VideoProgress.Phase) { lock.lock(); items.append(p); lock.unlock() }
    var values: [VideoProgress.Phase] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class LockedFirst: @unchecked Sendable {
    private let lock = NSLock()
    private var first: VideoProgress.Phase?
    var value: VideoProgress.Phase? { lock.withLock { first } }
    func set(_ p: VideoProgress.Phase) { lock.withLock { if first == nil { first = p } } }
}
