import XCTest
import AnalysisKit
import CleanUpFeature
import HalcyonStore
import LibraryKit
import LibraryKitTesting
import PreferenceKit
@testable import TrainFeature

private let embedderID = "test-embedder"
private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

private func asset(_ id: String, minute: Int = 0, favourite: Bool = false, album: Bool = false,
                   type: MediaType = .image) -> AssetInfo {
    AssetInfo(id: id, creationDate: t0.addingTimeInterval(Double(minute) * 60), modificationDate: t0,
              mediaType: type, pixelWidth: 4000, pixelHeight: 3000, fileSize: 1,
              isFavorite: favourite, isScreenshot: false, isInUserAlbum: album, hasAdjustments: false)
}

private func embedding(_ i: Int = 0) -> [Float] {
    var v = [Float](repeating: 0, count: 512)
    v[0] = 1; v[1] = Float(i) * 0.01
    return v
}

private let quality = QualitySignals(sharpness: 100, meanLuma: 0.5, darkFraction: 0.1, brightFraction: 0.1)

@MainActor
private struct Fixture {
    let cache: AnalysisCache
    let library: FakePhotoLibrary
    let preferences: PreferenceService
    let model: TrainModel

    /// `ids` are seeded with embeddings (+ quality) and spaced 30 minutes apart unless `minutes` says otherwise.
    init(assets: [AssetInfo], embedded: [String]? = nil, embedderID id: String? = embedderID,
         deleteBehavior: FakeDeleteBehavior = .succeed) async throws {
        cache = try AnalysisCache(path: ":memory:")
        library = FakePhotoLibrary(assets: assets, deleteBehavior: deleteBehavior)
        preferences = PreferenceService(cache: cache)
        for a in assets where embedded?.contains(a.id) ?? true {
            try await cache.upsertEmbeddingAsync(assetID: a.id, modificationDate: a.modificationDate,
                                                 embedderID: embedderID, embedding())
            try await cache.upsertQualityAsync(assetID: a.id, modificationDate: a.modificationDate, quality)
        }
        model = TrainModel(library: library, cache: cache, preferences: preferences, embedderID: id, seed: 42)
    }
}

private func spread(_ n: Int) -> [AssetInfo] { (0..<n).map { asset("a\($0)", minute: $0 * 30) } }

@MainActor
final class TrainModelTests: XCTestCase {
    private func currentSingle(_ m: TrainModel) -> AssetInfo? {
        if case .card(.single(let a)) = m.state { return a }
        return nil
    }

    func test_noEmbeddings_needsAnalysis() async throws {
        let f = try await Fixture(assets: spread(3), embedded: [])
        await f.model.start()
        XCTAssertEqual(f.model.state, .needsAnalysis)
    }

    func test_nilEmbedderID_modelMissing() async throws {
        let f = try await Fixture(assets: spread(3), embedderID: nil)
        await f.model.start()
        XCTAssertEqual(f.model.state, .modelMissing)
    }

    func test_answerRemove_marksAndLabels() async throws {
        let f = try await Fixture(assets: spread(3))
        await f.model.start()
        let a = try XCTUnwrap(currentSingle(f.model))
        await f.model.answerRemove()
        XCTAssertEqual(try f.cache.markedIDs(), [a.id])
        XCTAssertEqual(f.model.markedCount, 1)
        let samples = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples[0].assetID, a.id)
        XCTAssertTrue(samples[0].isRemove)
        XCTAssertEqual(samples[0].source, "train")
        XCTAssertEqual(samples[0].features.version, PreferenceFeatures.version(forEmbedder: embedderID))
        XCTAssertEqual(samples[0].features.values.count, PreferenceFeatures.dimension)
        XCTAssertNotEqual(currentSingle(f.model)?.id, a.id)
    }

    func test_trainModel_recordsActiveModelVersion() async throws {
        let f = try await Fixture(assets: spread(3))
        await f.model.start()
        await f.model.answerKeep()
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(s.map(\.features.version), [PreferenceFeatures.version(forEmbedder: embedderID)])
        XCTAssertNotEqual(PreferenceFeatures.version(forEmbedder: embedderID), 1)
    }

    func test_answerKeep_labelsWithoutMark() async throws {
        let f = try await Fixture(assets: spread(3))
        await f.model.start()
        await f.model.answerKeep()
        XCTAssertEqual(try f.cache.markedIDs(), [])
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(s.map(\.isRemove), [false])
    }

    func test_answeredPhotosNotShownAgain() async throws {
        let f = try await Fixture(assets: spread(3))
        await f.model.start()
        var seen: [String] = []
        for _ in 0..<3 {
            if let a = currentSingle(f.model) { seen.append(a.id) }
            await f.model.answerKeep()
        }
        XCTAssertEqual(Set(seen).count, 3)
        XCTAssertEqual(f.model.state, .needsAnalysis)
    }

    func test_undoRemove_unmarksAndDeletesLabel() async throws {
        let f = try await Fixture(assets: spread(3))
        await f.model.start()
        let a = try XCTUnwrap(currentSingle(f.model))
        await f.model.answerRemove()
        await f.model.undo()
        XCTAssertEqual(try f.cache.markedIDs(), [])
        XCTAssertEqual(f.model.markedCount, 0)
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertTrue(s.isEmpty)
        XCTAssertEqual(currentSingle(f.model)?.id, a.id)
    }

    func test_undo_limitedToTwentyActions() async throws {
        let f = try await Fixture(assets: spread(30))
        await f.model.start()
        for _ in 0..<25 { await f.model.answerKeep() }
        for _ in 0..<30 { await f.model.undo() }
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(s.count, 5)
    }

    func test_favouriteRemove_notMarked_notice() async throws {
        let f = try await Fixture(assets: spread(3))
        await f.model.start()
        let a = try XCTUnwrap(currentSingle(f.model))
        await f.library.replace(asset(a.id, favourite: true))
        await f.model.answerRemove()
        XCTAssertEqual(try f.cache.markedIDs(), [])
        XCTAssertEqual(f.model.noticeMessage, "Favourite — Halcyon won't remove it")
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(s.map(\.isRemove), [true])
    }

    func test_favouritesAndVideosNeverOffered() async throws {
        let f = try await Fixture(assets: [asset("fav", favourite: true), asset("vid", minute: 60, type: .video),
                                           asset("ok", minute: 120)])
        await f.model.start()
        XCTAssertEqual(currentSingle(f.model)?.id, "ok")
        await f.model.skip()
        XCTAssertEqual(f.model.state, .needsAnalysis)
    }

    func test_pairCard_everyEighth_whenNeighbourExists() async throws {
        let f = try await Fixture(assets: (0..<12).map { asset("a\($0)", minute: $0) })
        await f.model.start()
        for i in 1...7 {
            XCTAssertNotNil(currentSingle(f.model), "card \(i) should be single")
            await f.model.skip()
        }
        guard case .card(.pair(let l, let r)) = f.model.state else { return XCTFail("8th card should be a pair") }
        XCTAssertNotEqual(l.id, r.id)
    }

    func test_noPair_whenNoNeighbourWithinTenMinutes() async throws {
        let f = try await Fixture(assets: spread(12))
        await f.model.start()
        for _ in 1...7 { await f.model.skip() }
        XCTAssertNotNil(currentSingle(f.model))
    }

    func test_pair_neverIncludesFavouriteNeighbour() async throws {
        // Every photo has a favourite one minute away; nothing else is close.
        var assets = (0..<12).map { asset("a\($0)", minute: $0 * 30) }
        assets += (0..<12).map { asset("fav\($0)", minute: $0 * 30 + 1, favourite: true) }
        let f = try await Fixture(assets: assets)
        await f.model.start()
        for _ in 1...7 { await f.model.skip() }
        // Only favourites are close by, so no pair card may be offered.
        XCTAssertNotNil(currentSingle(f.model))
    }

    func test_choose_recordsTrainPair() async throws {
        let f = try await Fixture(assets: (0..<12).map { asset("a\($0)", minute: $0) })
        await f.model.start()
        for _ in 1...7 { await f.model.skip() }
        guard case .card(.pair(let l, let r)) = f.model.state else { return XCTFail("expected pair") }
        await f.model.choose(left: true)
        let pairs = try await f.cache.trainingPairsAsync()
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs[0].winnerID, l.id)
        XCTAssertEqual(pairs[0].loserID, r.id)
        XCTAssertEqual(pairs[0].source, "train-pair")
        let keys = try await f.cache.pairKeysAsync()
        XCTAssertEqual(keys.count, 1)
        await f.model.undo()
        let after = try await f.cache.trainingPairsAsync()
        XCTAssertTrue(after.isEmpty)
    }

    func test_chooseLeft_marksRightForRemoval_andLabelsIt() async throws {
        let (f, l, r) = try await pairFixture()
        await f.model.choose(left: true)
        XCTAssertEqual(try f.cache.markedIDs(), [r.id])
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(s.map(\.assetID), [r.id])
        XCTAssertEqual(s.map(\.isRemove), [true])
        XCTAssertFalse(try f.cache.markedIDs().contains(l.id))
    }

    func test_chooseRight_marksLeft_undoRestoresEverything() async throws {
        let (f, l, r) = try await pairFixture()
        await f.model.choose(left: false)
        XCTAssertEqual(try f.cache.markedIDs(), [l.id])
        await f.model.undo()
        XCTAssertEqual(try f.cache.markedIDs(), [])
        let singles = try await f.cache.trainingSinglesAsync()
        XCTAssertTrue(singles.isEmpty)
        let pairs = try await f.cache.trainingPairsAsync()
        XCTAssertTrue(pairs.isEmpty)
        XCTAssertEqual(f.model.state, .card(.pair(l, r)))
    }

    func test_choose_loserFavouritedSince_notMarked_notice() async throws {
        let (f, l, r) = try await pairFixture()
        await f.library.replace(asset(r.id, minute: 0, favourite: true))
        await f.model.choose(left: true)
        XCTAssertEqual(try f.cache.markedIDs(), [])
        XCTAssertEqual(f.model.noticeMessage, "Favourite — Halcyon won't remove it")
        _ = l
    }

    private func pairFixture() async throws -> (Fixture, AssetInfo, AssetInfo) {
        let f = try await Fixture(assets: (0..<12).map { asset("a\($0)", minute: $0) })
        await f.model.start()
        for _ in 1...7 { await f.model.skip() }
        guard case .card(.pair(let l, let r)) = f.model.state else { throw XCTSkip("expected pair") }
        return (f, l, r)
    }

    func test_keepBoth_labelsBothKeep_noPairNoMarks() async throws {
        let (f, l, r) = try await pairFixture()
        await f.model.keepBoth()
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(Set(s.map(\.assetID)), [l.id, r.id])
        XCTAssertEqual(s.map(\.isRemove), [false, false])
        XCTAssertEqual(Set(s.map(\.source)), ["train"])
        XCTAssertEqual(try f.cache.markedIDs(), [])
        let pairs = try await f.cache.trainingPairsAsync()
        XCTAssertTrue(pairs.isEmpty)
        if case .card(.pair(let l2, let r2)) = f.model.state { XCTAssertNotEqual(Set([l2.id, r2.id]), [l.id, r.id]) }
    }

    func test_removeBoth_labelsAndMarksBoth() async throws {
        let (f, l, r) = try await pairFixture()
        await f.model.removeBoth()
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(Set(s.map(\.assetID)), [l.id, r.id])
        XCTAssertEqual(s.map(\.isRemove), [true, true])
        XCTAssertEqual(Set(try f.cache.markedIDs()), [l.id, r.id])
        XCTAssertEqual(f.model.markedCount, 2)
        let pairs = try await f.cache.trainingPairsAsync()
        XCTAssertTrue(pairs.isEmpty)
    }

    func test_removeBoth_undo_restoresPairCard() async throws {
        let (f, l, r) = try await pairFixture()
        await f.model.removeBoth()
        await f.model.undo()
        XCTAssertEqual(try f.cache.markedIDs(), [])
        XCTAssertEqual(f.model.markedCount, 0)
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertTrue(s.isEmpty)
        XCTAssertEqual(f.model.state, .card(.pair(l, r)))
    }

    func test_removeBoth_favouritedSince_notMarked() async throws {
        let (f, l, r) = try await pairFixture()
        await f.library.replace(asset(l.id, minute: Int(l.creationDate!.timeIntervalSince(t0) / 60), favourite: true))
        await f.model.removeBoth()
        XCTAssertEqual(try f.cache.markedIDs(), [r.id])
        XCTAssertEqual(f.model.noticeMessage, "Favourite — Halcyon won't remove it")
    }

    func test_bothAnswers_ignoredOnSingleCard() async throws {
        let f = try await Fixture(assets: spread(3))
        await f.model.start()
        await f.model.removeBoth()
        await f.model.keepBoth()
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertTrue(s.isEmpty)
        XCTAssertEqual(try f.cache.markedIDs(), [])
    }

    func test_statusText_stages() async throws {
        let f = try await Fixture(assets: spread(1))
        let m = f.model
        XCTAssertEqual(m.statusText, "0 answers · learning · suggestions start at 20 keep and 20 remove answers")
        try recordN(f.cache, keep: 20, remove: 20)
        await f.preferences.retrainNow()
        XCTAssertEqual(m.statusText, "40 answers · learning · auto-tick off — needs 50 keep answers (20 so far)")
        try recordN(f.cache, keep: 30, remove: 0, from: 20)
        await f.preferences.retrainNow()
        XCTAssertEqual(m.statusText, "70 answers · learning · auto-tick off — needs 50 remove answers (20 so far)")
        try recordN(f.cache, keep: 0, remove: 30, from: 20)
        await f.preferences.retrainNow()
        XCTAssertEqual(f.preferences.status.trainKeep, 50)
        func status(qualified: Bool) -> PreferenceStatus {
            PreferenceStatus(trainKeep: 50, trainRemove: 50, deliberatePairs: 0, suggestionsActive: true,
                             qualified: qualified, pairActive: false, heldOutPrecision: nil)
        }
        XCTAssertEqual(TrainModel.statusText(for: status(qualified: true)), "100 answers · auto-tick on")
        XCTAssertEqual(TrainModel.statusText(for: status(qualified: false)),
                       "100 answers · learning · auto-tick off — not accurate enough yet")
    }

    func test_statusText_countsPairs() async throws {
        let f = try await Fixture(assets: spread(1))
        for i in 0..<3 {
            try f.cache.recordPair(winnerID: "w\(i)", loserID: "l\(i)", source: "train-pair",
                                   winner: preferenceSnapshot(remove: false, i), loser: preferenceSnapshot(remove: true, i))
        }
        await f.preferences.retrainNow()
        XCTAssertTrue(f.model.statusText.hasPrefix("3 answers · learning"))
    }

    private func recordN(_ cache: AnalysisCache, keep: Int, remove: Int, from: Int = 0) throws {
        for i in from..<(from + keep) {
            try cache.recordLabel(assetID: "k\(i)", isRemove: false, source: "train", features: preferenceSnapshot(remove: false, i))
        }
        for i in from..<(from + remove) {
            try cache.recordLabel(assetID: "r\(i)", isRemove: true, source: "train", features: preferenceSnapshot(remove: true, i))
        }
    }

    func test_deleteMarked_skipsChanged() async throws {
        let f = try await Fixture(assets: [asset("ok"), asset("fav", minute: 30), asset("alb", minute: 60),
                                           asset("inalbum", minute: 90, album: true), asset("gone", minute: 120)])
        for id in ["ok", "fav", "alb", "inalbum", "gone"] { try f.cache.mark(id) }
        let items = await f.model.markedItems()
        XCTAssertEqual(items.count, 5)
        await f.library.replace(asset("fav", minute: 30, favourite: true))
        await f.library.replace(asset("alb", minute: 60, album: true))
        _ = try await f.library.delete(ids: ["gone"])
        await f.model.deleteMarked(["ok", "fav", "alb", "inalbum", "gone"])
        let requests = await f.library.deleteRequests
        XCTAssertEqual(requests.last.map(Set.init), ["ok", "inalbum"])
        XCTAssertEqual(f.model.noticeMessage, "3 marked photos changed and were skipped.")
        let marked = try f.cache.markedIDs()
        XCTAssertEqual(Set(marked), ["fav", "alb"])
        XCTAssertEqual(f.model.markedCount, 2)
    }

    func test_markedItems_dropsVanishedMarks() async throws {
        let f = try await Fixture(assets: spread(3))
        for id in ["a0", "a1", "a2"] { try f.cache.mark(id) }
        _ = try await f.library.delete(ids: ["a1"])
        let items = await f.model.markedItems()
        XCTAssertEqual(items.map(\.id), ["a0", "a2"])
        XCTAssertEqual(try f.cache.markedIDs(), ["a0", "a2"])
        XCTAssertEqual(f.model.markedCount, 2)
    }

    func test_markedItems_fetchFailure_leavesMarks() async throws {
        let f = try await Fixture(assets: spread(2))
        try f.cache.mark("a0"); try f.cache.mark("a1")
        await f.library.setFetchByIDFails(true)
        let items = await f.model.markedItems()
        XCTAssertTrue(items.isEmpty)
        XCTAssertEqual(try f.cache.markedIDs(), ["a0", "a1"])
        XCTAssertEqual(f.model.markedCount, 2)
    }

    func test_markedItems_unmarksFavourites() async throws {
        let f = try await Fixture(assets: spread(2))
        try f.cache.mark("a0"); try f.cache.mark("a1")
        await f.library.replace(asset("a1", minute: 30, favourite: true))
        let items = await f.model.markedItems()
        XCTAssertEqual(items.map(\.id), ["a0"])
        XCTAssertEqual(try f.cache.markedIDs(), ["a0"])
        XCTAssertEqual(f.model.markedCount, 1)
    }

    func test_deleteMarked_skippedAndFailure_keepsBothNotices() async throws {
        let f = try await Fixture(assets: [asset("ok"), asset("fav", minute: 30)], deleteBehavior: .fail)
        try f.cache.mark("ok"); try f.cache.mark("fav")
        _ = await f.model.markedItems()
        await f.library.replace(asset("fav", minute: 30, favourite: true))
        await f.model.deleteMarked(["ok", "fav"])
        XCTAssertEqual(f.model.noticeMessage,
                       "1 marked photos changed and were skipped. Couldn't delete the marked photos.")
    }

    func test_deleteMarked_neverTouchesFavouritesViaLibrary() async throws {
        let f = try await Fixture(assets: [asset("fav", favourite: true)])
        try f.cache.mark("fav")
        _ = await f.model.markedItems()
        await f.model.deleteMarked(["fav"])
        let requests = await f.library.deleteRequests
        XCTAssertTrue(requests.isEmpty)
    }

    func test_deleteMarked_cancelled_keepsMarks() async throws {
        let f = try await Fixture(assets: spread(2), deleteBehavior: .cancel)
        try f.cache.mark("a0"); try f.cache.mark("a1")
        _ = await f.model.markedItems()
        await f.model.deleteMarked(["a0", "a1"])
        XCTAssertEqual(Set(try f.cache.markedIDs()), ["a0", "a1"])
        XCTAssertEqual(f.model.markedCount, 2)
        XCTAssertNil(f.model.noticeMessage)
    }

    func test_unmark_recordsTrainUnmarkKeep() async throws {
        let f = try await Fixture(assets: spread(2))
        try f.cache.mark("a0")
        _ = await f.model.markedItems()
        f.model.unmark("a0")
        await f.model.settle()
        XCTAssertEqual(try f.cache.markedIDs(), [])
        XCTAssertEqual(f.model.markedCount, 0)
        let s = try await f.cache.trainingSinglesAsync()
        XCTAssertEqual(s.map(\.source), ["train-unmark"])
        XCTAssertEqual(s.map(\.isRemove), [false])
    }

    func test_cardPicker_uncertaintyAndPairRules() {
        var rng = SplitMix64(seed: 7)
        let cands: [(id: String, features: [Float])] = [("a", [0.95]), ("b", [0.52]), ("c", [0.1])]
        XCTAssertNil(CardPicker.pickSingle(candidates: [], pRemove: nil, random: &rng))
        var counts: [String: Int] = [:]
        for _ in 0..<1000 {
            counts[CardPicker.pickSingle(candidates: cands, pRemove: { $0[0] }, random: &rng)!, default: 0] += 1
        }
        XCTAssertGreaterThan(counts["b"]!, 700)
        XCTAssertLessThan(counts["b"]!, 900)
        XCTAssertGreaterThan(counts["a"]!, 0)
        var seen = Set<String>()
        for _ in 0..<100 { seen.insert(CardPicker.pickSingle(candidates: cands, pRemove: nil, random: &rng)!) }
        XCTAssertEqual(seen, ["a", "b", "c"])

        let seed = (id: "s", embedding: [Float]([1, 0]))
        let n: [(id: String, embedding: [Float])] = [("near", [1, 0.1]), ("nearest", [1, 0.01]), ("far", [0, 1])]
        XCTAssertEqual(CardPicker.pickPair(seed: seed, neighbours: n, excludedKeys: []), "nearest")
        XCTAssertEqual(CardPicker.pickPair(seed: seed, neighbours: n, excludedKeys: ["nearest|s"]), "near")
        XCTAssertNil(CardPicker.pickPair(seed: seed, neighbours: [("far", [0, 1])], excludedKeys: []))
        XCTAssertNil(CardPicker.pickPair(seed: seed, neighbours: [("s", [1, 0])], excludedKeys: []))
    }
}

private func preferenceSnapshot(remove: Bool, _ i: Int) -> FeatureSnapshot {
    var v = [Float](repeating: 0, count: PreferenceFeatures.dimension)
    v[0] = remove ? 1 : -1
    v[1 + i % 20] = 0.1
    return FeatureSnapshot(version: PreferenceFeatures.mobileCLIPVersion, values: v)
}
