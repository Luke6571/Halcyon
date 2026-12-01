import AnalysisKit
import Foundation
import GRDB
import XCTest
@testable import HalcyonStore

final class LearningStoreTests: XCTestCase {
    private func snap(_ x: Float) -> FeatureSnapshot { FeatureSnapshot(version: 1, values: [x, 0.5, -1]) }

    func test_embedding_roundTripAndInvalidation() async throws {
        let c = try AnalysisCache(path: ":memory:")
        let d = Date(timeIntervalSince1970: 100)
        try await c.upsertEmbeddingAsync(assetID: "a", modificationDate: d, embedderID: "e1", [0.25, -0.5, 1])
        let v = try await c.fetchEmbeddingAsync(assetID: "a", modificationDate: d, embedderID: "e1")
        XCTAssertEqual(v, [0.25, -0.5, 1])
        let otherDate = try await c.fetchEmbeddingAsync(assetID: "a", modificationDate: Date(timeIntervalSince1970: 101), embedderID: "e1")
        XCTAssertNil(otherDate)
        let otherEmbedder = try await c.fetchEmbeddingAsync(assetID: "a", modificationDate: d, embedderID: "e2")
        XCTAssertNil(otherEmbedder)
        let ids = try await c.embeddedAssetIDsAsync(embedderID: "e1")
        XCTAssertEqual(ids, ["a"])
        let none = try await c.embeddedAssetIDsAsync(embedderID: "e2")
        XCTAssertEqual(none, [])
    }

    func test_latestLabelWins_andUndoRestoresPrevious() async throws {
        let c = try AnalysisCache(path: ":memory:")
        try c.recordLabel(assetID: "a", isRemove: false, source: "train", features: snap(1))
        let removeID = try c.recordLabel(assetID: "a", isRemove: true, source: "train", features: snap(2))
        var latest = try await c.latestLabelsAsync()
        XCTAssertEqual(latest, ["a": true])
        var singles = try await c.trainingSinglesAsync()
        XCTAssertEqual(singles.count, 1)
        XCTAssertTrue(singles[0].isRemove)
        XCTAssertEqual(singles[0].features, snap(2))
        try c.deleteLabel(id: removeID)
        latest = try await c.latestLabelsAsync()
        XCTAssertEqual(latest, ["a": false])
        singles = try await c.trainingSinglesAsync()
        XCTAssertEqual(singles.count, 1)
        XCTAssertFalse(singles[0].isRemove)
        XCTAssertEqual(singles[0].features, snap(1))
        // cascade removed the snapshot row
        let n = try await c.dbQueue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM labelFeatures") }
        XCTAssertEqual(n, 1)
    }

    func test_labelWithoutSnapshot_skippedForTraining_butCountsAsLatest() async throws {
        let c = try AnalysisCache(path: ":memory:")
        try c.recordLabel(assetID: "a", isRemove: false, source: "train", features: snap(1))
        try await c.recordLabelAsync(assetID: "a", isRemove: true, source: "cleanup-delete", features: nil)
        let singles = try await c.trainingSinglesAsync()
        XCTAssertTrue(singles.isEmpty)
        let latest = try await c.latestLabelsAsync()
        XCTAssertEqual(latest, ["a": true])
        try c.recordKeep(assetIDs: ["b"], source: "x")
        let l2 = try await c.latestLabelsAsync()
        XCTAssertEqual(l2["b"], false)
        let ids = try await c.labelledAssetIDsAsync(source: "train")
        XCTAssertEqual(ids, ["a"])
    }

    func test_deleteLabelsBySource() throws {
        let c = try AnalysisCache(path: ":memory:")
        try c.recordLabel(assetID: "a", isRemove: false, source: "cleanup-keepall", features: snap(1))
        try c.recordLabel(assetID: "a", isRemove: false, source: "train", features: snap(1))
        try c.deleteLabels(assetID: "a", source: "cleanup-keepall")
        XCTAssertEqual(try c.labels().map(\.source), ["train"])
    }

    func test_pair_uniqueAndOrdered() async throws {
        let c = try AnalysisCache(path: ":memory:")
        try c.recordPair(winnerID: "a", loserID: "b", source: "train-pair", winner: snap(1), loser: snap(2))
        try c.recordPair(winnerID: "a", loserID: "b", source: "train-pair", winner: snap(1), loser: snap(2))
        var pairs = try await c.trainingPairsAsync()
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs[0].winner, snap(1))
        XCTAssertEqual(pairs[0].loser, snap(2))
        try c.recordPair(winnerID: "b", loserID: "a", source: "train-pair", winner: snap(2), loser: snap(1))
        pairs = try await c.trainingPairsAsync()
        XCTAssertEqual(pairs.count, 2)
        let keys = try await c.pairKeysAsync()
        XCTAssertEqual(keys, ["a|b"])
    }

    func test_marks_persistAndUnmark() async throws {
        let c = try AnalysisCache(path: ":memory:")
        try c.mark("a"); try c.mark("b"); try c.mark("a")
        XCTAssertEqual(try c.markedIDs(), ["a", "b"])
        let m = try await c.markedIDsAsync()
        XCTAssertEqual(m, ["a", "b"])
        try c.unmark("a")
        XCTAssertEqual(try c.markedIDs(), ["b"])
    }

    func test_labelsDidChange_yieldsOnWrite() async throws {
        let c = try AnalysisCache(path: ":memory:")
        var it = c.labelsDidChange.makeAsyncIterator()
        try c.mark("a")
        let first: Void? = await it.next()
        XCTAssertNotNil(first)
        try c.recordLabel(assetID: "a", isRemove: true, source: "train", features: nil)
        let second: Void? = await it.next()
        XCTAssertNotNil(second)
    }

    func test_migration_fromV3_keepsExistingLabels() throws {
        let q = try DatabaseQueue()
        try Schema.migrator().migrate(q, upTo: "v3")
        try q.write { try $0.execute(sql: "INSERT INTO labels (assetID,label,source,createdAt) VALUES ('a','keep','s',1)") }
        try Schema.migrator().migrate(q)
        let n = try q.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM labels WHERE assetID='a'") }
        XCTAssertEqual(n, 1)
        let t = try q.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM marked") }
        XCTAssertEqual(t, 0)
    }

    func test_migration_v5_addsLabelsIndexOnV4Database() throws {
        let q = try DatabaseQueue()
        try Schema.migrator().migrate(q, upTo: "v4")
        let before = try q.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM sqlite_master WHERE name='labels_asset_created'") }
        XCTAssertEqual(before, 0)
        try Schema.migrator().migrate(q)
        let after = try q.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name='labels_asset_created'") }
        XCTAssertEqual(after, 1)
    }

    func test_asyncWriters_matchSyncTwins_andYield() async throws {
        let c = try AnalysisCache(path: ":memory:")
        let snap = FeatureSnapshot(version: 1, values: [1, 0])
        try await c.markAsync("a")
        XCTAssertEqual(try c.markedIDs(), ["a"])
        try await c.unmarkAsync("a")
        XCTAssertEqual(try c.markedIDs(), [])
        let id = try await c.recordLabelAsync(assetID: "a", isRemove: true, source: "s", features: nil)
        try await c.deleteLabelAsync(id: id)
        let n = try await c.dbQueue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM labels") }
        XCTAssertEqual(n, 0)
        try await c.recordPairAsync(winnerID: "w", loserID: "l", source: "p", winner: snap, loser: snap)
        let keys = try await c.pairKeysAsync()
        XCTAssertEqual(keys.count, 1)
        try await c.deletePairAsync(winnerID: "w", loserID: "l", source: "p")
        let keys2 = try await c.pairKeysAsync()
        XCTAssertTrue(keys2.isEmpty)
    }
}
