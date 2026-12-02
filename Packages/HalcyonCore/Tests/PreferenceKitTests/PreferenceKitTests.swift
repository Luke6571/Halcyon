import XCTest
import Foundation
import AnalysisKit
import LibraryKit
import HalcyonStore
@_spi(Testing) @testable import PreferenceKit

/// Deterministic SplitMix64 generator so synthetic data is identical on every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func gaussian() -> Float {
        let u1 = Double.random(in: Double.ulpOfOne..<1, using: &self)
        let u2 = Double.random(in: 0..<1, using: &self)
        return Float((-2 * log(u1)).squareRoot() * cos(2 * .pi * u2))
    }
}

final class PreferenceKitTests: XCTestCase {
    private let dim = PreferenceFeatures.dimension

    private func asset(shot: Bool = false, adjusted: Bool = false, w: Int = 4000, h: Int = 3000) -> AssetInfo {
        AssetInfo(id: "a", creationDate: nil, modificationDate: nil, mediaType: .image,
                  pixelWidth: w, pixelHeight: h, fileSize: 1,
                  isFavorite: false, isScreenshot: shot, isInUserAlbum: false, hasAdjustments: adjusted)
    }

    /// A raw feature vector: Gaussian noise, with dims 0..<5 shifted by `signal`.
    private func vector(_ rng: inout SeededGenerator, signal: Float) -> [Float] {
        (0..<dim).map { i in rng.gaussian() + (i < 5 ? signal : 0) }
    }

    private func snapshot(_ v: [Float]) -> FeatureSnapshot {
        FeatureSnapshot(version: PreferenceFeatures.mobileCLIPVersion, values: v)
    }

    /// `keep` keeps then `remove` removes, ids increasing from `startID`. With `flip`, that fraction of
    /// labels (chosen deterministically) is inverted relative to the features.
    private func singles(keep: Int, remove: Int, source: String = "train", startID: Int64 = 1,
                         flip: Double = 0, seed: UInt64 = 42) -> [SingleSample] {
        var rng = SeededGenerator(seed: seed)
        var out: [SingleSample] = []
        let total = keep + remove
        for i in 0..<total {
            let isRemove = i >= keep
            let flipped = flip > 0 && Double((i * 37) % 100) < flip * 100
            let featureRemove = flipped ? !isRemove : isRemove
            let v = vector(&rng, signal: featureRemove ? 1.5 : -1.5)
            out.append(SingleSample(labelID: startID + Int64(i), assetID: "\(source)-\(startID + Int64(i))",
                                    isRemove: isRemove, source: source, features: snapshot(v)))
        }
        return out
    }

    private func pairs(_ n: Int, source: String, seed: UInt64 = 7) -> [PairSample] {
        var rng = SeededGenerator(seed: seed)
        return (0..<n).map { i in
            // Noise on a few dimensions only; the rest are constant (std 0 → 1 in standardisation).
            var w = (0..<dim).map { i in i < 10 ? rng.gaussian() * 0.3 : 0 }
            var l = (0..<dim).map { i in i < 10 ? rng.gaussian() * 0.3 : 0 }
            w[0] += 1; l[0] -= 1
            return PairSample(winnerID: "w\(i)", loserID: "l\(i)", source: source,
                              winner: snapshot(w), loser: snapshot(l))
        }
    }

    // MARK: Features

    func test_vector_layoutAndMissingQuality() {
        let emb = [Float](repeating: 2, count: 512)
        let v = PreferenceFeatures.vector(embedding: emb, quality: nil, asset: asset(shot: true, adjusted: true))
        XCTAssertEqual(PreferenceFeatures.mobileCLIPVersion, 1)
        XCTAssertEqual(v.count, 526)
        XCTAssertEqual(v[0], Float(1.0 / 512.0.squareRoot()), accuracy: 1e-6, "embedding is L2-normalised")
        for i in 512...521 { XCTAssertEqual(v[i], 0, "quality slot \(i) is 0 when quality is missing") }
        XCTAssertEqual(v[522], 1, "qualityMissing")
        XCTAssertEqual(v[523], 1, "isScreenshot")
        XCTAssertEqual(v[524], 1, "hasAdjustments")
        XCTAssertEqual(v[525], Float(log2(12.0 + 0.01)), accuracy: 1e-5, "log2 megapixels")

        let q = QualitySignals(sharpness: 0.01, meanLuma: 0.4, darkFraction: 0.1, brightFraction: 0.2,
                               aesthetics: nil, isUtility: true, faceCount: 7, faceQuality: 0.6, eyesClosedCount: 2)
        let w = PreferenceFeatures.vector(embedding: emb, quality: q, asset: asset())
        XCTAssertEqual(w[512], Float(log10(0.01 + 1e-6)), accuracy: 1e-5)
        XCTAssertEqual(w[513], 0.4, accuracy: 1e-6)
        XCTAssertEqual(w[514], 0.1, accuracy: 1e-6)
        XCTAssertEqual(w[515], 0.2, accuracy: 1e-6)
        XCTAssertEqual(w[516], 0, "aesthetics missing → 0")
        XCTAssertEqual(w[517], 1, "aestheticsMissing")
        XCTAssertEqual(w[518], 1, "isUtility")
        XCTAssertEqual(w[519], 5, "faceCount capped at 5")
        XCTAssertEqual(w[520], 2, "eyesClosedCount")
        XCTAssertEqual(w[521], 0.6, accuracy: 1e-6, "faceQuality")
        XCTAssertEqual(w[522], 0, "qualityMissing")
        XCTAssertEqual(w[523], 0)
        XCTAssertEqual(w[524], 0)
    }

    // MARK: Logistic regression

    func test_logistic_separatesLinearData() {
        var rng = SeededGenerator(seed: 1)
        var x: [[Float]] = [], y: [Float] = []
        for i in 0..<200 {
            let label: Float = i % 2 == 0 ? 1 : 0
            x.append(vector(&rng, signal: label == 1 ? 1.5 : -1.5))
            y.append(label)
        }
        let start = Date()
        let model = LogisticRegression.fit(x: x, y: y, weights: Array(repeating: 1, count: 200),
                                           lambda: 1.0, fitBias: true)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0, "training 200×526 must be fast")
        var correct = 0
        for i in 0..<200 where (model.probability(x[i]) >= 0.5) == (y[i] == 1) { correct += 1 }
        XCTAssertGreaterThan(Double(correct) / 200, 0.95)
    }

    func test_logistic_weightsMatter() {
        var rng = SeededGenerator(seed: 3)
        var x: [[Float]] = [], y: [Float] = []
        for i in 0..<40 {
            let label: Float = i % 2 == 0 ? 1 : 0
            x.append([rng.gaussian() + (label == 1 ? 0.5 : -0.5), rng.gaussian(), rng.gaussian()])
            y.append(label)
        }
        let duplicated = LogisticRegression.fit(x: x + [x[0]], y: y + [y[0]],
                                                weights: Array(repeating: 1, count: 41), lambda: 1.0, fitBias: true)
        var w = Array(repeating: Float(1), count: 40); w[0] = 2
        let weighted = LogisticRegression.fit(x: x, y: y, weights: w, lambda: 1.0, fitBias: true)
        let unweighted = LogisticRegression.fit(x: x, y: y, weights: Array(repeating: 1, count: 40),
                                                lambda: 1.0, fitBias: true)
        for probe in [x[0], x[1], [2, -1, 0.5], [-1, 1, 1]] {
            XCTAssertEqual(duplicated.probability(probe), weighted.probability(probe), accuracy: 1e-3)
        }
        XCTAssertNotEqual(weighted.probability(x[0]), unweighted.probability(x[0]), accuracy: 1e-4,
                          "a weight of 2 must change the fit")
    }

    // MARK: Single model

    func test_single_oneClass_returnsNil() {
        XCTAssertNil(SingleModel.train(singles(keep: 40, remove: 0)))
        XCTAssertNil(SingleModel.train(singles(keep: 10, remove: 4)))
        XCTAssertNotNil(SingleModel.train(singles(keep: 5, remove: 5)))
        let s = PreferenceTrainer.snapshot(singles: singles(keep: 40, remove: 0), pairs: [], latest: [:], generation: 1)
        XCTAssertNil(s.single)
        XCTAssertEqual(s.status.trainKeep, 40)
        XCTAssertEqual(s.status.trainRemove, 0)
        XCTAssertFalse(s.status.suggestionsActive)
        XCTAssertFalse(s.status.qualified)
        XCTAssertNil(s.pRemove(singles(keep: 1, remove: 0)[0].features.values))
    }

    func test_single_ignoresStaleFeatureVersionsAndWrongDimension() {
        let good = singles(keep: 5, remove: 4)
        let staleRemove = SingleSample(labelID: 99, assetID: "x", isRemove: true, source: "train",
                                       features: FeatureSnapshot(version: 0, values: good[8].features.values))
        let shortRemove = SingleSample(labelID: 100, assetID: "y", isRemove: true, source: "train",
                                       features: snapshot([1, 2, 3]))
        XCTAssertNil(SingleModel.train(good + [staleRemove, shortRemove]), "only 4 usable removes")
        let s = PreferenceTrainer.snapshot(singles: good + [staleRemove, shortRemove], pairs: [], latest: [:],
                                           generation: 1)
        XCTAssertEqual(s.status.trainRemove, 4)
    }

    func test_version_mobileCLIPIsOne_othersStableAndDistinct() {
        XCTAssertEqual(PreferenceFeatures.version(forEmbedder: "mobileclip-s2-image@3e0a7bf"), 1)
        XCTAssertEqual(PreferenceFeatures.version(forEmbedder: nil), 1)
        let other = PreferenceFeatures.version(forEmbedder: "other@1")
        XCTAssertEqual(other, PreferenceFeatures.version(forEmbedder: "other@1"))
        XCTAssertGreaterThanOrEqual(other, 1000)
        XCTAssertNotEqual(PreferenceFeatures.version(forEmbedder: "a"), PreferenceFeatures.version(forEmbedder: "b"))
    }

    func test_trainer_ignoresSamplesOfOtherVersion() {
        let mobile = singles(keep: 30, remove: 30)
        let s = PreferenceTrainer.snapshot(singles: mobile, pairs: [], latest: [:], generation: 1, featureVersion: 2000)
        XCTAssertNil(s.single)
        XCTAssertEqual(s.status.trainKeep, 0)
        XCTAssertEqual(s.status.trainRemove, 0)
        let same = PreferenceTrainer.snapshot(singles: mobile, pairs: [], latest: [:], generation: 1, featureVersion: 1)
        XCTAssertNotNil(same.single)
    }

    func test_single_learnsDirection() {
        let model = SingleModel.train(singles(keep: 30, remove: 30))!
        // Probes carry only the signal dimensions (noise at its mean of 0).
        let removeLike = (0..<dim).map { $0 < 5 ? Float(1.5) : 0 }
        let keepLike = removeLike.map { -$0 }
        XCTAssertGreaterThan(model.pRemove(removeLike), 0.75)
        XCTAssertLessThan(model.pRemove(keepLike), 0.25)
    }

    func test_status_thresholds_countTrainOnly() {
        let implicit = singles(keep: 60, remove: 0, source: "cleanup-untick", startID: 1000, seed: 5)
        let s19 = PreferenceTrainer.snapshot(singles: implicit + singles(keep: 19, remove: 19), pairs: [],
                                             latest: [:], generation: 1)
        XCTAssertEqual(s19.status.trainKeep, 19)
        XCTAssertEqual(s19.status.trainRemove, 19)
        XCTAssertNotNil(s19.single)
        XCTAssertFalse(s19.status.suggestionsActive)
        XCTAssertNil(s19.pRemove(Array(repeating: 0, count: dim)))

        let s20 = PreferenceTrainer.snapshot(singles: implicit + singles(keep: 20, remove: 20), pairs: [],
                                             latest: [:], generation: 2)
        XCTAssertTrue(s20.status.suggestionsActive)
        XCTAssertFalse(s20.status.qualified)
        XCTAssertNotNil(s20.pRemove(Array(repeating: 0, count: dim)))
        XCTAssertEqual(s20.generation, 2)
    }

    // MARK: Qualification

    func test_qualification_needs50_50_andPrecision() {
        let below = Qualification.evaluate(singles(keep: 49, remove: 60))
        XCTAssertFalse(below.qualified)
        XCTAssertGreaterThanOrEqual(below.precision ?? 0, 0.95, "fails on the 50/50 count, not on precision")

        let separable = Qualification.evaluate(singles(keep: 60, remove: 60))
        XCTAssertTrue(separable.qualified)
        XCTAssertGreaterThanOrEqual(separable.precision ?? 0, 0.95)

        let noisy = Qualification.evaluate(singles(keep: 60, remove: 60, flip: 0.3))
        XCTAssertFalse(noisy.qualified)
        XCTAssertLessThan(noisy.precision ?? 0, 0.95)

        let s = PreferenceTrainer.snapshot(singles: singles(keep: 60, remove: 60), pairs: [], latest: [:],
                                           generation: 1)
        XCTAssertTrue(s.status.qualified)
        XCTAssertEqual(s.status.heldOutPrecision, separable.precision)
    }

    func test_qualification_doesNotCountImplicitLabels() {
        let implicit = singles(keep: 60, remove: 60, source: "cleanup-untick", startID: 1000, seed: 11)
        let r = Qualification.evaluate(implicit + singles(keep: 40, remove: 40))
        XCTAssertFalse(r.qualified, "only 40/40 train answers")
    }

    func test_qualification_isDeterministic() {
        let data = singles(keep: 60, remove: 60, flip: 0.1)
        let a = Qualification.evaluate(data), b = Qualification.evaluate(data.reversed())
        XCTAssertEqual(a.precision, b.precision)
        XCTAssertEqual(a.qualified, b.qualified)
    }

    // MARK: Pair model

    func test_pair_learnsDirection() {
        let model = PairModel.train(pairs(30, source: "train-pair"))!
        var high = [Float](repeating: 0, count: dim), low = high
        high[0] = 1; low[0] = -1
        XCTAssertGreaterThan(model.pBetter(high, than: low), 0.75)
        XCTAssertLessThan(model.pBetter(low, than: high), 0.25)
        XCTAssertEqual(model.pBetter(high, than: high), 0.5, accuracy: 1e-5, "no bias term")
        XCTAssertNil(PairModel.train([]))
    }

    func test_pair_activeOnlyWithDeliberatePairs() {
        let inferred = PreferenceTrainer.snapshot(singles: [], pairs: pairs(30, source: "cleanup-delete"),
                                                  latest: [:], generation: 1)
        XCTAssertNotNil(inferred.pair)
        XCTAssertEqual(inferred.status.deliberatePairs, 0)
        XCTAssertFalse(inferred.status.pairActive)
        XCTAssertNil(inferred.pBetter(Array(repeating: 0, count: dim), Array(repeating: 0, count: dim)))

        let few = PreferenceTrainer.snapshot(singles: [], pairs: pairs(19, source: "train-pair"),
                                             latest: [:], generation: 1)
        XCTAssertFalse(few.status.pairActive)

        let deliberate = PreferenceTrainer.snapshot(
            singles: [], pairs: pairs(20, source: "train-pair") + pairs(5, source: "viewer-swap", seed: 8),
            latest: [:], generation: 1)
        XCTAssertTrue(deliberate.status.pairActive)
        XCTAssertEqual(deliberate.status.trainPairs, 20)
        XCTAssertEqual(deliberate.status.deliberatePairs, 25)
        XCTAssertNotNil(deliberate.pBetter(Array(repeating: 0, count: dim), Array(repeating: 0, count: dim)))
    }

    // MARK: Snapshot

    func test_protectedKeeps_fromLatest() {
        let s = PreferenceTrainer.snapshot(singles: [], pairs: [],
                                           latest: ["keepA": false, "removeB": true, "keepC": false],
                                           generation: 3)
        XCTAssertEqual(s.protectedKeeps, ["keepA", "keepC"])
        XCTAssertEqual(s.generation, 3)
    }

    func test_fixedProbabilityModels_forTests() {
        let status = PreferenceStatus(trainKeep: 0, trainRemove: 0, deliberatePairs: 0,
                                      suggestionsActive: true, qualified: true, pairActive: true,
                                      heldOutPrecision: nil)
        let s = PreferenceSnapshot(single: SingleModel(fixedProbability: 0.93), pair: PairModel(fixedProbability: 0.8),
                                   status: status, protectedKeeps: [], generation: 0)
        XCTAssertEqual(s.pRemove([0]), 0.93)
        XCTAssertEqual(s.pBetter([0], [1]), 0.8)
    }
}
