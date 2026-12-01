@preconcurrency import AVFoundation
import AnalysisKit
import CoreGraphics
import Foundation
import HalcyonStore
import LibraryKit
import Recommender

public struct VideoProgress: Sendable, Equatable {
    public enum Phase: Sendable { case poster, sampling, grouping }
    public let phase: Phase
    public let processed: Int
    public let total: Int

    public init(phase: Phase, processed: Int, total: Int) {
        self.phase = phase; self.processed = processed; self.total = total
    }
}

public struct VideoAnalysisResult: Sendable {
    public let suggestions: [Suggestion]
    public let keepers: [String: AssetInfo]
    /// Every video, largest file first; unknown sizes last.
    public let largest: [AssetInfo]
    /// assetID -> signals, for every video that could be analysed (at least from its poster).
    public let signals: [String: VideoSignals]
    /// Videos that needed a look inside but could not be sampled (offline, setting off, timed out).
    public let notCheckedInsideIDs: Set<String>
    public let analyzedCount: Int
    /// The run stopped asking for iCloud copies after repeated failures; the rest were treated as poster-only.
    public let stoppedFetchingEarly: Bool
    public var notCheckedInside: Int { notCheckedInsideIDs.count }

    public init(suggestions: [Suggestion], keepers: [String: AssetInfo], largest: [AssetInfo],
                signals: [String: VideoSignals], notCheckedInsideIDs: Set<String>, analyzedCount: Int,
                stoppedFetchingEarly: Bool = false) {
        self.suggestions = suggestions; self.keepers = keepers; self.largest = largest
        self.signals = signals; self.notCheckedInsideIDs = notCheckedInsideIDs; self.analyzedCount = analyzedCount
        self.stoppedFetchingEarly = stoppedFetchingEarly
    }
}

/// Stops a run from asking for iCloud copies once `limit` candidates in a row had none (unavailable or timed out).
/// A successful fetch resets the count. Stays tripped for the rest of the run.
final class FetchBreaker: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var failures = 0
    private var tripped = false
    private var skipped = false

    init(limit: Int) { self.limit = limit }

    var isTripped: Bool { lock.withLock { tripped } }
    /// True once at least one candidate was skipped because the breaker had tripped.
    var didSkip: Bool { lock.withLock { skipped } }

    func record(success: Bool) {
        lock.withLock {
            if success { failures = 0; return }
            failures += 1
            if failures >= limit { tripped = true }
        }
    }

    func noteSkipped() { lock.withLock { skipped = true } }
}

public actor VideoPipeline {
    static let consecutiveFetchFailureLimit = 3

    private static let posterMaxPixel = 512
    private static let posterConcurrency = 4
    /// Stand-in duration for a video whose length is unknown (nil in Photos and not measurable). It sits between
    /// the accidental (<= 3 s) and long (>= 60 s) thresholds, so neither rule can match it.
    static let unknownDuration: TimeInterval = 30

    private let library: any PhotoLibrary
    private let cache: AnalysisCache
    private let analyzer: VideoAnalyzer
    private let sampleTimeout: TimeInterval
    /// Completes when the most recently started run (and every run before it) has fully finished.
    private var current: Task<Void, Never>?

    public init(library: any PhotoLibrary, cache: AnalysisCache, worker: VisionWorker, semantic: SemanticClassifier?) {
        self.init(library: library, cache: cache, worker: worker, semantic: semantic,
                  sampleTimeout: VideoThresholds.timeout)
    }

    init(library: any PhotoLibrary, cache: AnalysisCache, worker: VisionWorker, semantic: SemanticClassifier?,
         sampleTimeout: TimeInterval) {
        self.library = library
        self.cache = cache
        self.analyzer = VideoAnalyzer(worker: worker, semantic: semantic)
        self.sampleTimeout = sampleTimeout
    }

    /// Runs are serialized: a run starts only after every earlier run, including cancelled ones, has fully
    /// finished. A run cancelled while waiting throws `CancellationError` right away.
    public func run(
        range: DateRange, allowNetwork: Bool, onProgress: @Sendable (VideoProgress) -> Void
    ) async throws -> VideoAnalysisResult {
        let previous = current
        let (finished, finish) = AsyncStream<Never>.makeStream()
        current = Task {
            await previous?.value
            for await _ in finished {}
        }
        defer { finish.finish() }
        if let previous { try await Self.wait(for: previous) }
        return try await execute(range: range, allowNetwork: allowNetwork, onProgress: onProgress)
    }

    private struct Outcome: Sendable {
        var signals: VideoSignals?
        /// Needed sampling but could not get it (unavailable or timed out).
        var notChecked = false
    }

    private func execute(
        range: DateRange, allowNetwork: Bool, onProgress: @Sendable (VideoProgress) -> Void
    ) async throws -> VideoAnalysisResult {
        try Task.checkCancellation()
        let videos = try await library.assets(in: range, mediaTypes: [.video])
        let candidates = Self.candidateIDs(videos)
        let library = self.library, cache = self.cache, analyzer = self.analyzer
        let timeout = sampleTimeout
        let breaker = FetchBreaker(limit: Self.consecutiveFetchFailureLimit)

        // 1. Cache first; everything else gets poster-only signals (cached unless it still needs sampling).
        var outcomes: [String: Outcome] = [:]
        var processed = 0
        onProgress(VideoProgress(phase: .poster, processed: 0, total: videos.count))
        let phase1: [(AssetInfo, Outcome?, Bool)] = try await Self.boundedMap(videos, limit: Self.posterConcurrency, work: { info in
            let needsSampling = candidates.contains(info.id)
            if let hit = try await Self.cached(info, cache: cache),
               hit.sampled || hit.sampleUnreadable || !needsSampling {
                return (info, Outcome(signals: hit), false)
            }
            guard needsSampling else {
                guard let poster = try await Self.poster(info, library: library, allowNetwork: allowNetwork),
                      let s = try await Self.analyse(analyzer, poster: poster, asset: nil, info: info, sample: false, timeout: timeout)
                else { return (info, nil, false) }
                try? await cache.upsertVideoAsync(assetID: info.id, modificationDate: info.modificationDate, s)
                return (info, Outcome(signals: s), false)
            }
            return (info, nil, true)
        }, each: {
            processed += 1
            onProgress(VideoProgress(phase: .poster, processed: processed, total: videos.count))
        })
        var toSample: [AssetInfo] = []
        for (info, outcome, needs) in phase1 {
            if let outcome { outcomes[info.id] = outcome } else if needs { toSample.append(info) }
        }

        // 2. Sample candidates, at most `maxConcurrentSampling` at a time.
        var sampled = 0
        onProgress(VideoProgress(phase: .sampling, processed: 0, total: toSample.count))
        let phase2: [Outcome] = try await Self.boundedMap(toSample, limit: VideoThresholds.maxConcurrentSampling, work: { info in
            try await Self.sample(info, library: library, cache: cache, analyzer: analyzer,
                                  allowNetwork: allowNetwork, timeout: timeout, breaker: breaker)
        }, each: {
            sampled += 1
            onProgress(VideoProgress(phase: .sampling, processed: sampled, total: toSample.count))
        })
        for (info, outcome) in zip(toSample, phase2) { outcomes[info.id] = outcome }

        // 3. Recommend.
        try Task.checkCancellation()
        onProgress(VideoProgress(phase: .grouping, processed: 0, total: 1))
        var signals: [String: VideoSignals] = [:]
        for (id, o) in outcomes { if let s = o.signals { signals[id] = s } }
        let (suggestions, keepers) = VideoRecommender.suggestions(for: videos, signals: { signals[$0] })
        let largest = videos.sorted { a, b in
            switch (a.fileSize, b.fileSize) {
            case let (x?, y?): return x != y ? x > y : a.id < b.id
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.id < b.id
            }
        }
        onProgress(VideoProgress(phase: .grouping, processed: 1, total: 1))
        return VideoAnalysisResult(suggestions: suggestions, keepers: keepers, largest: largest, signals: signals,
                                   notCheckedInsideIDs: Set(outcomes.filter { $0.value.notChecked }.keys),
                                   analyzedCount: signals.count, stoppedFetchingEarly: breaker.didSkip)
    }

    /// Ids of videos worth looking inside: very short, long, or with another video within the takes window.
    static func candidateIDs(_ videos: [AssetInfo]) -> Set<String> {
        var out = Set<String>()
        for v in videos {
            // An unknown duration is not a candidate on its own (only a neighbour can make it one).
            guard let d = v.duration else { continue }
            if d <= VideoThresholds.accidentalMaxDuration || d >= VideoThresholds.longMinDuration { out.insert(v.id) }
        }
        let dated = videos.compactMap { v in v.creationDate.map { (v.id, $0) } }.sorted { $0.1 < $1.1 }
        for i in dated.indices.dropLast() where dated[i + 1].1.timeIntervalSince(dated[i].1) <= VideoThresholds.takesWindow {
            out.insert(dated[i].0); out.insert(dated[i + 1].0)
        }
        return out
    }

    /// A cache read failure is a miss; only cancellation is rethrown.
    private static func cached(_ info: AssetInfo, cache: AnalysisCache) async throws -> VideoSignals? {
        do {
            return try await cache.fetchVideoAsync(assetID: info.id, modificationDate: info.modificationDate)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// nil = unavailable. Only cancellation is rethrown.
    private static func poster(_ info: AssetInfo, library: any PhotoLibrary, allowNetwork: Bool) async throws -> CGImage? {
        do {
            return try await library.thumbnail(for: info.id, maxPixel: posterMaxPixel, allowNetwork: allowNetwork)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private static func analyse(_ analyzer: VideoAnalyzer, poster: CGImage, asset: AVAsset?, info: AssetInfo,
                                duration: TimeInterval? = nil, sample: Bool, timeout: TimeInterval) async throws -> VideoSignals? {
        do {
            return try await analyzer.analyse(poster: poster, asset: asset, duration: duration ?? info.duration ?? unknownDuration,
                                              sample: sample, timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// Caching rules: cache only a completed sample, or an unreadable copy (as poster-only, so it is not
    /// retried forever). An unavailable copy or a timeout is never cached and counts as not checked inside.
    private static func sample(
        _ info: AssetInfo, library: any PhotoLibrary, cache: AnalysisCache, analyzer: VideoAnalyzer,
        allowNetwork: Bool, timeout: TimeInterval, breaker: FetchBreaker
    ) async throws -> Outcome {
        guard let poster = try await poster(info, library: library, allowNetwork: allowNetwork) else {
            return Outcome(signals: nil, notChecked: true)
        }
        if breaker.isTripped {
            breaker.noteSkipped()
            let s = try await analyse(analyzer, poster: poster, asset: nil, info: info, sample: false, timeout: timeout)
            return Outcome(signals: s, notChecked: true)
        }
        let asset: AVAsset?
        do {
            asset = try await library.lowQualityVideo(for: info.id, allowNetwork: allowNetwork, timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            asset = nil
        }
        guard let asset else {
            breaker.record(success: false)
            let s = try await analyse(analyzer, poster: poster, asset: nil, info: info, sample: false, timeout: timeout)
            return Outcome(signals: s, notChecked: true)
        }
        // A nil duration is read from the fetched copy; if that fails too, the stand-in keeps duration rules off.
        var measured: TimeInterval?
        if info.duration == nil, let d = try? await asset.load(.duration).seconds, d.isFinite, d > 0 { measured = d }
        try Task.checkCancellation()
        guard var s = try await analyse(analyzer, poster: poster, asset: asset, info: info, duration: measured,
                                        sample: true, timeout: timeout)
        else {
            // The sample failed outright: fall back to poster-only signals (uncached, retried next run).
            let fallback = try await analyse(analyzer, poster: poster, asset: nil, info: info, duration: measured,
                                             sample: false, timeout: timeout)
            return Outcome(signals: fallback, notChecked: true)
        }
        breaker.record(success: s.sampled || s.sampleUnreadable)
        if s.sampled {
            try? await cache.upsertVideoAsync(assetID: info.id, modificationDate: info.modificationDate, s)
            return Outcome(signals: s)
        }
        if s.sampleUnreadable {
            s.sampleIncomplete = false
            try? await cache.upsertVideoAsync(assetID: info.id, modificationDate: info.modificationDate, s)
            return Outcome(signals: s)
        }
        return Outcome(signals: s, notChecked: true)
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
