import AnalysisKit
import Foundation
import GRDB
import XCTest
@testable import HalcyonStore

final class AnalysisCacheTests: XCTestCase {
    private func print(_ n: Int = 4) -> FeaturePrint {
        let floats = (0..<n).map { Float($0) * 0.5 }
        return FeaturePrint(data: floats.withUnsafeBufferPointer { Data(buffer: $0) }, elementCount: n)
    }

    private func sample(_ id: String = "a", mod: Date? = Date(timeIntervalSince1970: 1000),
                        hash: UInt64 = 42, sha: Data? = nil) -> CachedAnalysis {
        CachedAnalysis(assetID: id, modificationDate: mod, dHash: hash, featurePrint: print(), sha256: sha)
    }

    func test_upsertThenFetch_roundTrips() throws {
        let cache = try AnalysisCache(path: ":memory:")
        let a = sample(sha: Data([1, 2, 3]))
        try cache.upsert(a)
        XCTAssertEqual(try cache.fetch(assetID: "a", modificationDate: a.modificationDate), a)
        XCTAssertNil(try cache.fetch(assetID: "missing", modificationDate: a.modificationDate))
    }

    func test_fetch_nilModDate_matchesNilOnly() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.upsert(sample(mod: nil))
        XCTAssertNotNil(try cache.fetch(assetID: "a", modificationDate: nil))
        XCTAssertNil(try cache.fetch(assetID: "a", modificationDate: Date(timeIntervalSince1970: 1)))
    }

    func test_fetch_staleModificationDate_returnsNil() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.upsert(sample())
        XCTAssertNil(try cache.fetch(assetID: "a", modificationDate: Date(timeIntervalSince1970: 2000)))
        XCTAssertNil(try cache.fetch(assetID: "a", modificationDate: nil))
    }

    func test_dHashHighBit_roundTrips() throws {
        let cache = try AnalysisCache(path: ":memory:")
        let a = sample(hash: 0x8000_0000_0000_0001)
        try cache.upsert(a)
        XCTAssertEqual(try cache.fetch(assetID: "a", modificationDate: a.modificationDate)?.dHash, 0x8000_0000_0000_0001)
    }

    func test_recordKeep_appendsLabels() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.recordKeep(assetIDs: ["x", "y"], source: "cleanup")
        try cache.recordKeep(assetIDs: ["z"], source: "train")
        let l = try cache.labels()
        XCTAssertEqual(l.map(\.assetID), ["x", "y", "z"])
        XCTAssertEqual(l.map(\.label), ["keep", "keep", "keep"])
        XCTAssertEqual(l.map(\.source), ["cleanup", "cleanup", "train"])
    }

    func test_setChecksum_persists() throws {
        let cache = try AnalysisCache(path: ":memory:")
        let a = sample()
        try cache.upsert(a)
        try cache.setChecksum(assetID: "a", sha256: Data([9]))
        XCTAssertEqual(try cache.fetch(assetID: "a", modificationDate: a.modificationDate)?.sha256, Data([9]))
    }

    func test_upsert_sameModDate_preservesChecksum() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.upsert(sample(sha: Data([7])))
        try cache.upsert(sample(hash: 99, sha: nil))
        let got = try cache.fetch(assetID: "a", modificationDate: Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(got?.sha256, Data([7]))
        XCTAssertEqual(got?.dHash, 99)
    }

    func test_upsert_changedModDate_clearsChecksum() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.upsert(sample(sha: Data([7])))
        let newDate = Date(timeIntervalSince1970: 3000)
        try cache.upsert(sample(mod: newDate, sha: nil))
        XCTAssertNil(try cache.fetch(assetID: "a", modificationDate: newDate)?.sha256)
    }

    func test_fetch_differentRevision_returnsNil() throws {
        let cache = try AnalysisCache(path: ":memory:")
        let a = sample()
        try cache.upsert(a)
        try cache.dbQueue.write {
            try $0.execute(sql: "UPDATE analysis SET featurePrintRevision = featurePrintRevision + 1")
        }
        XCTAssertNil(try cache.fetch(assetID: "a", modificationDate: a.modificationDate))
    }

    func test_fetch_corruptBlobLength_returnsNil() throws {
        let cache = try AnalysisCache(path: ":memory:")
        let a = sample()
        try cache.upsert(a)
        try cache.dbQueue.write {
            try $0.execute(sql: "UPDATE analysis SET featurePrint = ?", arguments: [Data([1, 2, 3])])
        }
        XCTAssertNil(try cache.fetch(assetID: "a", modificationDate: a.modificationDate))
    }

    // MARK: Kept list

    func test_markKept_thenRead() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.markKept([])
        XCTAssertEqual(try cache.keptCount(), 0)
        try cache.markKept([("a", Date(timeIntervalSince1970: 5)), ("b", nil)])
        let kept = try cache.keptModificationDates()
        XCTAssertEqual(try cache.keptCount(), 2)
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept["a"], .some(Date(timeIntervalSince1970: 5)))
        XCTAssertEqual(kept["b"], .some(nil))
        XCTAssertNil(kept["c"])
    }

    func test_markKept_upsertsNewModDate() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.markKept([("a", Date(timeIntervalSince1970: 5))])
        try cache.markKept([("a", Date(timeIntervalSince1970: 9))])
        XCTAssertEqual(try cache.keptCount(), 1)
        XCTAssertEqual(try cache.keptModificationDates()["a"], .some(Date(timeIntervalSince1970: 9)))
    }

    func test_unmarkKept() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.markKept([("a", nil), ("b", nil), ("c", nil)])
        try cache.unmarkKept(assetIDs: ["a", "c", "zzz"])
        XCTAssertEqual(Set(try cache.keptModificationDates().keys), ["b"])
    }

    func test_resetKept_clearsAll() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.markKept([("a", nil), ("b", nil)])
        try cache.resetKept()
        XCTAssertEqual(try cache.keptCount(), 0)
    }

    func test_v1Database_migratesToV2() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("v1.sqlite").path
        do {
            let q = try DatabaseQueue(path: path)
            try Schema.migrator().migrate(q, upTo: "v1")
            try q.write { db in
                try db.execute(sql: """
                    INSERT INTO analysis (assetID, modificationDate, dHash, featurePrint, featurePrintElementCount, featurePrintRevision)
                    VALUES ('old', 1000, 1, x'00', 0, \(FeaturePrinter.revision))
                    """)
            }
        }
        let cache = try AnalysisCache(path: path)
        try cache.dbQueue.read { db in
            XCTAssertTrue(try db.tableExists("kept"))
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM analysis"), 1)
        }
        XCTAssertEqual(try cache.keptCount(), 0)
    }

    // MARK: Quality

    private func quality(aesthetics: Double? = nil) -> QualitySignals {
        QualitySignals(sharpness: 0.12, meanLuma: 0.5, darkFraction: 0.01, brightFraction: 0.02,
                       aesthetics: aesthetics, isUtility: true, faceCount: 2, faceQuality: 0.7, eyesClosedCount: 1)
    }

    func test_quality_roundTrip() throws {
        let cache = try AnalysisCache(path: ":memory:")
        let mod = Date(timeIntervalSince1970: 1000)
        let withAes = quality(aesthetics: 0.3)
        try cache.upsertQuality(assetID: "a", modificationDate: mod, withAes)
        XCTAssertEqual(try cache.fetchQuality(assetID: "a", modificationDate: mod), withAes)
        let noAes = QualitySignals(sharpness: 1, meanLuma: 0.2, darkFraction: 0, brightFraction: 0)
        try cache.upsertQuality(assetID: "b", modificationDate: nil, noAes)
        XCTAssertEqual(try cache.fetchQuality(assetID: "b", modificationDate: nil), noAes)
        XCTAssertNil(try cache.fetchQuality(assetID: "missing", modificationDate: mod))
    }

    func test_quality_async_roundTrip() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        let mod = Date(timeIntervalSince1970: 1000)
        try await cache.upsertQualityAsync(assetID: "a", modificationDate: mod, quality())
        let got = try await cache.fetchQualityAsync(assetID: "a", modificationDate: mod)
        XCTAssertEqual(got, quality())
    }

    func test_quality_staleModificationDate_nil() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.upsertQuality(assetID: "a", modificationDate: Date(timeIntervalSince1970: 1000), quality())
        XCTAssertNil(try cache.fetchQuality(assetID: "a", modificationDate: Date(timeIntervalSince1970: 2000)))
        XCTAssertNil(try cache.fetchQuality(assetID: "a", modificationDate: nil))
    }

    func test_quality_oldRevision_nil() throws {
        let cache = try AnalysisCache(path: ":memory:")
        try cache.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO quality (assetID, modificationDate, revision, sharpness, meanLuma, darkFraction,
                brightFraction, faceCount, eyesClosedCount, createdAt) VALUES ('a', 1000, 0, 1, 1, 0, 0, 0, 0, 0)
                """)
        }
        XCTAssertNil(try cache.fetchQuality(assetID: "a", modificationDate: Date(timeIntervalSince1970: 1000)))
    }

    func test_migration_fromV2_keepsAnalysisRows() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("db.sqlite").path
        let a = sample(sha: Data([9]))
        do {
            let q = try DatabaseQueue(path: path)
            try Schema.migrator().migrate(q, upTo: "v2")
            try q.write { db in
                try db.execute(sql: """
                    INSERT INTO analysis (assetID, modificationDate, dHash, featurePrint, featurePrintElementCount,
                    featurePrintRevision, sha256) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [a.assetID, a.modificationDate?.timeIntervalSince1970, Int64(bitPattern: a.dHash),
                                     a.featurePrint.data, a.featurePrint.elementCount, FeaturePrinter.revision, a.sha256])
            }
        }
        let cache = try AnalysisCache(path: path)
        XCTAssertEqual(try cache.fetch(assetID: "a", modificationDate: a.modificationDate), a)
        XCTAssertNil(try cache.fetchQuality(assetID: "a", modificationDate: a.modificationDate))
    }
}
