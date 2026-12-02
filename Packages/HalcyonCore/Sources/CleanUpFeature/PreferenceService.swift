import Foundation
import Observation
import HalcyonStore
import PreferenceKit

/// Keeps a trained `PreferenceSnapshot` up to date with the label store.
@MainActor @Observable
public final class PreferenceService {
    public private(set) var snapshot: PreferenceSnapshot?
    public private(set) var status = PreferenceStatus(trainKeep: 0, trainRemove: 0, deliberatePairs: 0,
                                                      suggestionsActive: false, qualified: false,
                                                      pairActive: false, heldOutPrecision: nil)
    /// Incremented each time a new snapshot is published (0 = none yet).
    public private(set) var generation = 0

    @ObservationIgnored private let cache: AnalysisCache
    @ObservationIgnored private let debounce: Duration
    /// Feature version of the active image model; snapshots of other models are ignored.
    @ObservationIgnored private let featureVersion: Int
    @ObservationIgnored private var listener: Task<Void, Never>?
    /// The latest retrain; the next one waits for it so snapshots publish in order.
    @ObservationIgnored private var running: Task<Void, Never>?

    public init(cache: AnalysisCache, debounce: Duration = .seconds(1),
                featureVersion: Int = PreferenceFeatures.mobileCLIPVersion) {
        self.cache = cache
        self.debounce = debounce
        self.featureVersion = featureVersion
    }

    /// Trains once now, then retrains `debounce` after the labels stop changing. Calling it again does nothing.
    public func start() {
        guard listener == nil else { return }
        let stream = cache.labelsDidChange
        let debounce = self.debounce
        listener = Task { [weak self] in
            await self?.retrainNow()
            var pending: Task<Void, Never>?
            for await _ in stream {
                pending?.cancel()
                pending = Task { [weak self] in
                    try? await Task.sleep(for: debounce)
                    guard !Task.isCancelled else { return }
                    await self?.retrainNow()
                }
            }
            pending?.cancel()
        }
    }

    /// Reads all label snapshots, trains off the main actor and publishes the result.
    public func retrainNow() async {
        let previous = running
        let cache = self.cache, featureVersion = self.featureVersion
        let task = Task { [weak self] in
            await previous?.value
            let singles: [SingleSample], pairs: [PairSample], latest: [String: Bool]
            do {
                singles = try await cache.trainingSinglesAsync()
                pairs = try await cache.trainingPairsAsync()
                latest = try await cache.latestLabelsAsync()
            } catch {
                return // keep the previous snapshot; the next label change retries
            }
            guard let self else { return }
            let next = self.generation + 1
            let snapshot = await Task.detached(priority: .utility) {
                PreferenceTrainer.snapshot(singles: singles, pairs: pairs, latest: latest, generation: next,
                                           featureVersion: featureVersion)
            }.value
            self.snapshot = snapshot
            self.status = snapshot.status
            self.generation = next
        }
        running = task
        await task.value
    }
}
