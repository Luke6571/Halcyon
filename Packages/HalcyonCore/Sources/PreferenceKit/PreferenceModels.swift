import Foundation
import HalcyonStore

/// Label sources, weights and thresholds (see the M3 plan's Global Constraints).
public enum PreferenceSources {
    public static let train = "train"
    public static let trainPair = "train-pair"
    public static let trainUnmark = "train-unmark"
    public static let cleanupUntick = "cleanup-untick"
    public static let cleanupKeepAll = "cleanup-keepall"
    public static let viewerSwap = "viewer-swap"
    public static let cleanupDelete = "cleanup-delete"
    public static let deleteBoth = "delete-both"
    // Video clean-up labels carry no feature snapshot, so they never reach training; they record the user's choices.
    public static let videosUntick = "videos-untick"
    public static let videosKeepAll = "videos-keepall"
    public static let videosDelete = "videos-delete"
    public static let videosSwap = "videos-swap"

    /// Train answers weigh 1.0; every other (implicit) single-label source weighs 0.5.
    public static func singleWeight(_ source: String) -> Float {
        source == train ? 1.0 : 0.5
    }

    /// Deliberate pairs (Train pair cards, viewer swaps) weigh 1.0; pairs inferred from deleted
    /// duplicates (and any other source) weigh 0.25.
    public static func pairWeight(_ source: String) -> Float {
        isDeliberatePair(source) ? 1.0 : 0.25
    }

    public static func isDeliberatePair(_ source: String) -> Bool {
        source == trainPair || source == viewerSwap
    }
}

public enum PreferenceThresholds {
    public static let lambda: Float = 1.0
    /// Minimum keep and remove samples (any source) before a single model is trained at all.
    public static let minSinglePerClass = 5
    /// `train` keeps and removes needed for learned suggestions.
    public static let suggestionsPerClass = 20
    /// `train` keeps and removes needed for auto-tick qualification.
    public static let qualifiedPerClass = 50
    public static let qualifiedProbability: Float = 0.90
    public static let qualifiedPrecision = 0.95
    public static let qualifiedMinPredictions = 10
    public static let pairActiveCount = 20
}

private extension FeatureSnapshot {
    func isUsable(_ expected: Int) -> Bool {
        PreferenceFeatures.isUsable(version: version, values: values, expected: expected)
    }
}

// MARK: - Single model

/// P(the user removes this photo).
public struct SingleModel: Sendable {
    private enum Backing: Sendable {
        case regression(LogisticRegression)
        case fixed(Float)
    }
    private let backing: Backing

    init(regression: LogisticRegression) { backing = .regression(regression) }

    /// A model that always answers `fixedProbability`, for tests.
    @_spi(Testing) public init(fixedProbability: Float) { backing = .fixed(fixedProbability) }

    public func pRemove(_ features: [Float]) -> Float {
        switch backing {
        case .regression(let r): r.probability(features)
        case .fixed(let p): p
        }
    }

    /// Trains on every usable sample (weighted by source). Nil unless there are at least 5 keeps and
    /// 5 removes; samples with a stale feature version or wrong dimension are ignored.
    public static func train(_ samples: [SingleSample],
                             featureVersion: Int = PreferenceFeatures.mobileCLIPVersion) -> SingleModel? {
        let usable = samples.filter { $0.features.isUsable(featureVersion) }
        let removes = usable.count(where: \.isRemove)
        let keeps = usable.count - removes
        guard keeps >= PreferenceThresholds.minSinglePerClass,
              removes >= PreferenceThresholds.minSinglePerClass else { return nil }
        return SingleModel(regression: fitSingles(usable))
    }

    /// Fits a regression on already-filtered samples, with no class-count gate.
    static func fitSingles(_ usable: [SingleSample]) -> LogisticRegression {
        LogisticRegression.fit(x: usable.map(\.features.values),
                               y: usable.map { $0.isRemove ? 1 : 0 },
                               weights: usable.map { PreferenceSources.singleWeight($0.source) },
                               lambda: PreferenceThresholds.lambda, fitBias: true)
    }
}

// MARK: - Pair model

/// Bradley–Terry preference between two photos: logistic regression on the feature difference.
public struct PairModel: Sendable {
    private enum Backing: Sendable {
        case regression(LogisticRegression)
        case fixed(Float)
    }
    private let backing: Backing

    init(regression: LogisticRegression) { backing = .regression(regression) }

    /// A model that always answers `fixedProbability`, for tests.
    @_spi(Testing) public init(fixedProbability: Float) { backing = .fixed(fixedProbability) }

    /// P(`a` is the better shot than `b`).
    public func pBetter(_ a: [Float], than b: [Float]) -> Float {
        switch backing {
        case .regression(let r):
            guard a.count == b.count else { return 0.5 }
            return r.probability(zip(a, b).map { $0 - $1 })
        case .fixed(let p):
            return p
        }
    }

    /// Trains on (winner − loser → 1) and the mirrored (loser − winner → 0), with no bias.
    /// Nil when there are no usable pairs.
    public static func train(_ pairs: [PairSample],
                             featureVersion: Int = PreferenceFeatures.mobileCLIPVersion) -> PairModel? {
        let usable = pairs.filter { $0.winner.isUsable(featureVersion) && $0.loser.isUsable(featureVersion) }
        guard !usable.isEmpty else { return nil }
        var x: [[Float]] = [], y: [Float] = [], w: [Float] = []
        x.reserveCapacity(usable.count * 2)
        for p in usable {
            let diff = zip(p.winner.values, p.loser.values).map { $0 - $1 }
            let weight = PreferenceSources.pairWeight(p.source)
            x.append(diff); y.append(1); w.append(weight)
            x.append(diff.map { -$0 }); y.append(0); w.append(weight)
        }
        return PairModel(regression: LogisticRegression.fit(x: x, y: y, weights: w,
                                                            lambda: PreferenceThresholds.lambda, fitBias: false))
    }
}

// MARK: - Status and snapshot

public struct PreferenceStatus: Sendable, Equatable {
    /// Usable `train` keep / remove answers.
    public var trainKeep: Int
    public var trainRemove: Int
    /// Usable deliberate pair labels (`train-pair` and `viewer-swap`).
    public var deliberatePairs: Int
    /// Learned Maybe suggestions are on (≥ 20 / 20 train answers and a single model exists).
    public var suggestionsActive: Bool
    /// Auto-tick is allowed (see `Qualification`).
    public var qualified: Bool
    /// The pair model is consulted (≥ 20 deliberate pairs).
    public var pairActive: Bool
    /// Cross-validated precision at p ≥ 0.90 on held-out `train` answers; nil when not measurable.
    public var heldOutPrecision: Double?
    /// Usable pair labels with source `train-pair`.
    public var trainPairs: Int

    public init(trainKeep: Int, trainRemove: Int, deliberatePairs: Int, suggestionsActive: Bool,
                qualified: Bool, pairActive: Bool, heldOutPrecision: Double?, trainPairs: Int = 0) {
        self.trainKeep = trainKeep
        self.trainRemove = trainRemove
        self.deliberatePairs = deliberatePairs
        self.suggestionsActive = suggestionsActive
        self.qualified = qualified
        self.pairActive = pairActive
        self.heldOutPrecision = heldOutPrecision
        self.trainPairs = trainPairs
    }
}

/// An immutable set of trained models plus what they may be used for.
public struct PreferenceSnapshot: Sendable {
    public var single: SingleModel?
    public var pair: PairModel?
    public var status: PreferenceStatus
    /// Photos whose latest label is "keep": never suggested or promoted.
    public var protectedKeeps: Set<String>
    public var generation: Int

    public init(single: SingleModel?, pair: PairModel?, status: PreferenceStatus,
                protectedKeeps: Set<String>, generation: Int) {
        self.single = single
        self.pair = pair
        self.status = status
        self.protectedKeeps = protectedKeeps
        self.generation = generation
    }

    /// P(remove), or nil unless learned suggestions are active.
    public func pRemove(_ f: [Float]) -> Float? {
        guard status.suggestionsActive, let single else { return nil }
        return single.pRemove(f)
    }

    /// P(`a` better than `b`), or nil unless the pair model is active.
    public func pBetter(_ a: [Float], _ b: [Float]) -> Float? {
        guard status.pairActive, let pair else { return nil }
        return pair.pBetter(a, than: b)
    }
}

// MARK: - Qualification

/// Decides whether the single model is trustworthy enough to auto-tick.
public enum Qualification {
    /// Stratified k-fold cross-validation. Every usable sample (weighted by source) is used for fitting;
    /// precision is measured on held-out `train` samples predicted at p ≥ 0.90.
    ///
    /// Folds are deterministic: within each class, samples are sorted by labelID and assigned round-robin.
    /// `precision` is nil when CV cannot run (fewer than `folds` samples in a class) or nothing held out
    /// reaches p ≥ 0.90. `qualified` needs ≥ 50 / 50 `train` answers, ≥ 10 such held-out predictions and
    /// precision ≥ 0.95.
    public static func evaluate(_ samples: [SingleSample], folds: Int = 5,
                                featureVersion: Int = PreferenceFeatures.mobileCLIPVersion)
        -> (precision: Double?, qualified: Bool) {
        let usable = samples.filter { $0.features.isUsable(featureVersion) }
        let keeps = usable.filter { !$0.isRemove }.sorted { $0.labelID < $1.labelID }
        let removes = usable.filter(\.isRemove).sorted { $0.labelID < $1.labelID }
        guard folds >= 2, keeps.count >= folds, removes.count >= folds else { return (nil, false) }

        var assignment: [(sample: SingleSample, fold: Int)] = []
        for (i, s) in keeps.enumerated() { assignment.append((s, i % folds)) }
        for (i, s) in removes.enumerated() { assignment.append((s, i % folds)) }

        var predicted = 0, correct = 0
        for fold in 0..<folds {
            let heldOut = assignment.filter { $0.fold == fold && $0.sample.source == PreferenceSources.train }
            guard !heldOut.isEmpty else { continue }
            let model = SingleModel.fitSingles(assignment.filter { $0.fold != fold }.map(\.sample))
            for entry in heldOut where model.probability(entry.sample.features.values)
                >= PreferenceThresholds.qualifiedProbability {
                predicted += 1
                if entry.sample.isRemove { correct += 1 }
            }
        }
        let precision: Double? = predicted > 0 ? Double(correct) / Double(predicted) : nil
        let trainKeeps = keeps.count(where: { $0.source == PreferenceSources.train })
        let trainRemoves = removes.count(where: { $0.source == PreferenceSources.train })
        let qualified = trainKeeps >= PreferenceThresholds.qualifiedPerClass
            && trainRemoves >= PreferenceThresholds.qualifiedPerClass
            && predicted >= PreferenceThresholds.qualifiedMinPredictions
            && (precision ?? 0) >= PreferenceThresholds.qualifiedPrecision
        return (precision, qualified)
    }
}

// MARK: - Trainer

public enum PreferenceTrainer {
    /// Trains both models from label snapshots of `featureVersion` (the active image model's); snapshots made
    /// with another model are ignored. `latest` maps asset id → latest label is "remove".
    public static func snapshot(singles: [SingleSample], pairs: [PairSample], latest: [String: Bool],
                                generation: Int,
                                featureVersion: Int = PreferenceFeatures.mobileCLIPVersion) -> PreferenceSnapshot {
        let usableSingles = singles.filter { $0.features.isUsable(featureVersion) }
        let usablePairs = pairs.filter { $0.winner.isUsable(featureVersion) && $0.loser.isUsable(featureVersion) }
        let train = usableSingles.filter { $0.source == PreferenceSources.train }
        let trainRemove = train.count(where: \.isRemove)
        let trainKeep = train.count - trainRemove
        let deliberatePairs = usablePairs.count(where: { PreferenceSources.isDeliberatePair($0.source) })
        let trainPairs = usablePairs.count(where: { $0.source == PreferenceSources.trainPair })

        let single = SingleModel.train(usableSingles, featureVersion: featureVersion)
        let pair = PairModel.train(usablePairs, featureVersion: featureVersion)
        let qualification = single == nil ? (precision: nil, qualified: false)
                                           : Qualification.evaluate(usableSingles, featureVersion: featureVersion)

        let status = PreferenceStatus(
            trainKeep: trainKeep, trainRemove: trainRemove, deliberatePairs: deliberatePairs,
            suggestionsActive: single != nil
                && trainKeep >= PreferenceThresholds.suggestionsPerClass
                && trainRemove >= PreferenceThresholds.suggestionsPerClass,
            qualified: qualification.qualified,
            pairActive: pair != nil && deliberatePairs >= PreferenceThresholds.pairActiveCount,
            heldOutPrecision: qualification.precision,
            trainPairs: trainPairs)
        let protectedKeeps = Set(latest.compactMap { $0.value ? nil : $0.key })
        return PreferenceSnapshot(single: single, pair: pair, status: status,
                                  protectedKeeps: protectedKeeps, generation: generation)
    }
}
