import AnalysisKit
import Foundation
import GRDB

public struct CachedAnalysis: Sendable, Hashable {
    public let assetID: String
    public let modificationDate: Date?
    public let dHash: UInt64
    public let featurePrint: FeaturePrint
    public let sha256: Data?
    public init(assetID: String, modificationDate: Date?, dHash: UInt64, featurePrint: FeaturePrint, sha256: Data?) {
        self.assetID = assetID; self.modificationDate = modificationDate
        self.dHash = dHash; self.featurePrint = featurePrint; self.sha256 = sha256
    }
}

public final class AnalysisCache: Sendable {
    let dbQueue: DatabaseQueue
    /// Yields (newest-only buffered, never blocks) after every label, pair or mark write or delete.
    public let labelsDidChange: AsyncStream<Void>
    let changeContinuation: AsyncStream<Void>.Continuation

    /// `":memory:"` opens an in-memory database; otherwise the parent directory is created if needed.
    public init(path: String) throws {
        (labelsDidChange, changeContinuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        if path == ":memory:" {
            dbQueue = try DatabaseQueue()
        } else {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            dbQueue = try DatabaseQueue(path: path)
        }
        try Schema.migrator().migrate(dbQueue)
    }

    /// Returns nil on a miss, a changed modification date, a different Vision revision, or a corrupt blob.
    public func fetch(assetID: String, modificationDate: Date?) throws -> CachedAnalysis? {
        try dbQueue.read { db in try Self.fetch(db, assetID: assetID, modificationDate: modificationDate) }
    }

    /// Async variant of `fetch`: suspends instead of blocking while GRDB works on its own queue.
    public func fetchAsync(assetID: String, modificationDate: Date?) async throws -> CachedAnalysis? {
        try await dbQueue.read { db in try Self.fetch(db, assetID: assetID, modificationDate: modificationDate) }
    }

    private static func fetch(_ db: Database, assetID: String, modificationDate: Date?) throws -> CachedAnalysis? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM analysis WHERE assetID = ?", arguments: [assetID])
        else { return nil }
        let stored: Double? = row["modificationDate"]
        guard stored == modificationDate?.timeIntervalSince1970 else { return nil }
        let revision: Int = row["featurePrintRevision"]
        let count: Int = row["featurePrintElementCount"]
        let blob: Data = row["featurePrint"]
        guard revision == FeaturePrinter.revision, count >= 0, blob.count == count * MemoryLayout<Float>.size
        else { return nil }
        let hash: Int64 = row["dHash"]
        return CachedAnalysis(
            assetID: assetID,
            modificationDate: stored.map(Date.init(timeIntervalSince1970:)),
            dHash: UInt64(bitPattern: hash),
            featurePrint: FeaturePrint(data: blob, elementCount: count),
            sha256: row["sha256"])
    }

    /// Keeps an existing checksum when the new value is nil and the modification date is unchanged.
    public func upsert(_ a: CachedAnalysis) throws {
        try dbQueue.write { db in try Self.upsert(db, a) }
    }

    /// Async variant of `upsert`.
    public func upsertAsync(_ a: CachedAnalysis) async throws {
        try await dbQueue.write { db in try Self.upsert(db, a) }
    }

    private static func upsert(_ db: Database, _ a: CachedAnalysis) throws {
        let newMod = a.modificationDate?.timeIntervalSince1970
        var sha = a.sha256
        if sha == nil,
           let row = try Row.fetchOne(db, sql: "SELECT modificationDate, sha256 FROM analysis WHERE assetID = ?",
                                      arguments: [a.assetID]),
           (row["modificationDate"] as Double?) == newMod {
            sha = row["sha256"]
        }
        try db.execute(sql: """
            INSERT OR REPLACE INTO analysis
            (assetID, modificationDate, dHash, featurePrint, featurePrintElementCount, featurePrintRevision, sha256)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, arguments: [a.assetID, newMod, Int64(bitPattern: a.dHash), a.featurePrint.data,
                             a.featurePrint.elementCount, FeaturePrinter.revision, sha])
    }

    // MARK: Quality

    /// Returns nil on a miss, a changed modification date, or a different `QualitySignals.revision`.
    public func fetchQuality(assetID: String, modificationDate: Date?) throws -> QualitySignals? {
        try dbQueue.read { db in try Self.fetchQuality(db, assetID: assetID, modificationDate: modificationDate) }
    }

    /// Async variant of `fetchQuality`.
    public func fetchQualityAsync(assetID: String, modificationDate: Date?) async throws -> QualitySignals? {
        try await dbQueue.read { db in try Self.fetchQuality(db, assetID: assetID, modificationDate: modificationDate) }
    }

    private static func fetchQuality(_ db: Database, assetID: String, modificationDate: Date?) throws -> QualitySignals? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM quality WHERE assetID = ?", arguments: [assetID])
        else { return nil }
        let stored: Double? = row["modificationDate"]
        guard stored == modificationDate?.timeIntervalSince1970 else { return nil }
        let revision: Int = row["revision"]
        guard revision == QualitySignals.revision else { return nil }
        return QualitySignals(
            sharpness: row["sharpness"], meanLuma: row["meanLuma"],
            darkFraction: row["darkFraction"], brightFraction: row["brightFraction"],
            aesthetics: row["aesthetics"], isUtility: row["isUtility"],
            faceCount: row["faceCount"], faceQuality: row["faceQuality"],
            eyesClosedCount: row["eyesClosedCount"])
    }

    public func upsertQuality(assetID: String, modificationDate: Date?, _ q: QualitySignals) throws {
        try dbQueue.write { db in try Self.upsertQuality(db, assetID: assetID, modificationDate: modificationDate, q) }
    }

    /// Async variant of `upsertQuality`.
    public func upsertQualityAsync(assetID: String, modificationDate: Date?, _ q: QualitySignals) async throws {
        try await dbQueue.write { db in try Self.upsertQuality(db, assetID: assetID, modificationDate: modificationDate, q) }
    }

    private static func upsertQuality(_ db: Database, assetID: String, modificationDate: Date?,
                                      _ q: QualitySignals) throws {
        try db.execute(sql: """
            INSERT OR REPLACE INTO quality
            (assetID, modificationDate, revision, sharpness, meanLuma, darkFraction, brightFraction,
             aesthetics, isUtility, faceCount, faceQuality, eyesClosedCount, createdAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [assetID, modificationDate?.timeIntervalSince1970, QualitySignals.revision,
                             q.sharpness, q.meanLuma, q.darkFraction, q.brightFraction,
                             q.aesthetics, q.isUtility, q.faceCount, q.faceQuality, q.eyesClosedCount,
                             Date().timeIntervalSince1970])
    }

    public func setChecksum(assetID: String, sha256: Data) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE analysis SET sha256 = ? WHERE assetID = ?", arguments: [sha256, assetID])
        }
    }

    /// Async variant of `setChecksum`.
    public func setChecksumAsync(assetID: String, sha256: Data) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "UPDATE analysis SET sha256 = ? WHERE assetID = ?", arguments: [sha256, assetID])
        }
    }

    public func recordKeep(assetIDs: [String], source: String) throws {
        let now = Date().timeIntervalSince1970
        try dbQueue.write { db in
            for id in assetIDs {
                try db.execute(sql: "INSERT INTO labels (assetID, label, source, createdAt) VALUES (?, 'keep', ?, ?)",
                               arguments: [id, source, now])
            }
        }
        changeContinuation.yield()
    }

    public func labels() throws -> [(assetID: String, label: String, source: String)] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT assetID, label, source FROM labels ORDER BY createdAt, id")
                .map { (assetID: $0["assetID"], label: $0["label"], source: $0["source"]) }
        }
    }

    // MARK: Kept list

    /// Upserts kept photos with their modification date at the time of keeping.
    public func markKept(_ items: [(assetID: String, modificationDate: Date?)]) throws {
        guard !items.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        try dbQueue.write { db in
            for item in items {
                try db.execute(sql: "INSERT OR REPLACE INTO kept (assetID, modificationDate, createdAt) VALUES (?, ?, ?)",
                               arguments: [item.assetID, item.modificationDate?.timeIntervalSince1970, now])
            }
        }
    }

    public func unmarkKept(assetIDs: [String]) throws {
        try dbQueue.write { db in
            for id in assetIDs {
                try db.execute(sql: "DELETE FROM kept WHERE assetID = ?", arguments: [id])
            }
        }
    }

    /// Kept modification dates exactly as stored: seconds since 1970. Compare them with
    /// `date?.timeIntervalSince1970`, never by turning them back into a Date: that round trip is
    /// not exact for sub-second dates, so a kept photo would stop matching.
    public func keptModificationDates() throws -> [String: TimeInterval?] {
        try dbQueue.read { db in
            var result: [String: TimeInterval?] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT assetID, modificationDate FROM kept") {
                let mod: Double? = row["modificationDate"]
                result.updateValue(mod, forKey: row["assetID"])
            }
            return result
        }
    }

    public func keptCount() throws -> Int {
        try dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM kept") ?? 0 }
    }

    public func resetKept() throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM kept") }
    }
}
